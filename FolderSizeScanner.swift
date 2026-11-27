import Foundation
import os

struct VolumeChoice: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String

    var id: String { url.path }
}

struct RowUpdate: Sendable {
    let path: String
    let bytes: Int64?
    let itemCount: Int?
    let permissionDenied: Bool
    let complete: Bool
}

enum PathScope {
    static func shouldDrop(_ candidate: String, under root: String, preserving: [String]) -> Bool {
        if root == "/" {
            let kept = preserving.contains { mount in
                mount != "/" && (candidate == mount || candidate.hasPrefix(mount + "/"))
            }
            return !kept
        }
        return candidate == root || candidate.hasPrefix(root + "/")
    }
}

actor FolderSizeCache {
    struct Entry: Sendable {
        var bytes: Int64?
        var itemCount: Int?
        var permissionDenied: Bool
    }

    private var storage: [String: Entry] = [:]

    func entries(for paths: [String]) -> [String: Entry] {
        var result: [String: Entry] = [:]
        result.reserveCapacity(paths.count)
        for path in paths {
            if let entry = storage[path] {
                result[path] = entry
            }
        }
        return result
    }

    func store(_ entry: Entry, for path: String) {
        storage[path] = entry
    }

    func invalidate(under root: String, preserving: [String]) {
        storage = storage.filter { key, _ in
            !PathScope.shouldDrop(key, under: root, preserving: preserving)
        }
    }
}

enum FolderSizeScanner {
    struct Child: Sendable {
        let url: URL
        let name: String
        let isDirectory: Bool
        let path: String
    }

    struct ListResult: Sendable {
        var children: [Child]
        var unreadable: Bool
    }

    static func mountedVolumes() -> [VolumeChoice] {
        let keys: [URLResourceKey] = [.volumeNameKey]
        let found = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        var volumes: [VolumeChoice] = []
        var seen = Set<String>()
        for url in found {
            let standardized = url.standardizedFileURL
            let path = standardized.path
            guard seen.insert(path).inserted else { continue }
            volumes.append(VolumeChoice(url: standardized, name: volumeTitle(for: standardized, path: path)))
        }
        if !seen.contains("/") {
            let root = URL(fileURLWithPath: "/")
            volumes.append(VolumeChoice(url: root, name: volumeTitle(for: root, path: "/")))
        }
        volumes.sort { lhs, rhs in
            if lhs.url.path == "/" { return true }
            if rhs.url.path == "/" { return false }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return volumes
    }

    static func allMountPaths() -> Set<String> {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        var paths = Set(urls.map { $0.standardizedFileURL.path })
        paths.insert("/")
        return paths
    }

    static func volumeRoot(for url: URL, mounts: Set<String>) -> String {
        let path = url.standardizedFileURL.path
        var best = "/"
        for mount in mounts where mount != "/" {
            if path == mount || path.hasPrefix(mount + "/") {
                if mount.count > best.count {
                    best = mount
                }
            }
        }
        return best
    }

    static func isForeignMount(_ path: String, volumeRoot: String, mounts: Set<String>) -> Bool {
        path != volumeRoot && mounts.contains(path)
    }

    static func listChildren(of url: URL, volumeRoot: String, mounts: Set<String>) -> ListResult {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .localizedNameKey,
            .nameKey
        ]
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: Array(keys),
                options: []
            )
            var children: [Child] = []
            children.reserveCapacity(items.count)
            for item in items {
                let values = try? item.resourceValues(forKeys: keys)
                if values?.isSymbolicLink == true {
                    continue
                }
                let path = item.standardizedFileURL.path
                if isForeignMount(path, volumeRoot: volumeRoot, mounts: mounts) {
                    continue
                }
                let localized = values?.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = localized.isEmpty ? item.lastPathComponent : localized
                children.append(
                    Child(
                        url: item,
                        name: name.isEmpty ? path : name,
                        isDirectory: values?.isDirectory == true,
                        path: path
                    )
                )
            }
            return ListResult(children: children, unreadable: false)
        } catch {
            return ListResult(children: [], unreadable: true)
        }
    }

    static func measure(
        child: Child,
        volumeRoot: String,
        mounts: Set<String>,
        cache: FolderSizeCache,
        onProgress: @escaping @Sendable (RowUpdate) -> Void
    ) async {
        if Task.isCancelled {
            return
        }
        if child.isDirectory {
            await measureDirectory(
                child: child,
                volumeRoot: volumeRoot,
                mounts: mounts,
                cache: cache,
                onProgress: onProgress
            )
        } else {
            await measureFile(child: child, cache: cache, onProgress: onProgress)
        }
    }

    private static func measureFile(
        child: Child,
        cache: FolderSizeCache,
        onProgress: @escaping @Sendable (RowUpdate) -> Void
    ) async {
        if Task.isCancelled {
            return
        }
        let update: RowUpdate
        if let bytes = readAllocated(child.url) {
            update = RowUpdate(
                path: child.path,
                bytes: bytes,
                itemCount: nil,
                permissionDenied: false,
                complete: true
            )
        } else {
            update = RowUpdate(
                path: child.path,
                bytes: nil,
                itemCount: nil,
                permissionDenied: true,
                complete: true
            )
        }
        await cache.store(
            FolderSizeCache.Entry(
                bytes: update.bytes,
                itemCount: update.itemCount,
                permissionDenied: update.permissionDenied
            ),
            for: child.path
        )
        onProgress(update)
    }

    private static func measureDirectory(
        child: Child,
        volumeRoot: String,
        mounts: Set<String>,
        cache: FolderSizeCache,
        onProgress: @escaping @Sendable (RowUpdate) -> Void
    ) async {
        if Task.isCancelled || isForeignMount(child.path, volumeRoot: volumeRoot, mounts: mounts) {
            return
        }

        let denied = OSAllocatedUnfairLock(initialState: false)
        let keys: [URLResourceKey] = [
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: child.url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in
                denied.withLock { $0 = true }
                return true
            }
        ) else {
            let update = RowUpdate(
                path: child.path,
                bytes: nil,
                itemCount: nil,
                permissionDenied: true,
                complete: true
            )
            await cache.store(
                FolderSizeCache.Entry(bytes: nil, itemCount: nil, permissionDenied: true),
                for: child.path
            )
            onProgress(update)
            return
        }

        var bytes = readAllocated(child.url) ?? 0
        var count = 0
        var lastTick = Date.distantPast
        let keySet = Set(keys)

        while !Task.isCancelled, let item = enumerator.nextObject() as? URL {
            autoreleasepool {
                guard let values = try? item.resourceValues(forKeys: keySet) else {
                    denied.withLock { $0 = true }
                    count += 1
                    return
                }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    return
                }
                let path = item.standardizedFileURL.path
                if isForeignMount(path, volumeRoot: volumeRoot, mounts: mounts) {
                    enumerator.skipDescendants()
                    return
                }
                if let size = allocated(from: values) {
                    bytes += size
                }
                count += 1
            }

            let now = Date()
            if now.timeIntervalSince(lastTick) >= 0.2 {
                lastTick = now
                onProgress(
                    RowUpdate(
                        path: child.path,
                        bytes: bytes,
                        itemCount: count,
                        permissionDenied: denied.withLock { $0 },
                        complete: false
                    )
                )
            }
        }

        if Task.isCancelled {
            return
        }

        let permissionDenied = denied.withLock { $0 }
        let unreadable = permissionDenied && count == 0
        let update = RowUpdate(
            path: child.path,
            bytes: unreadable ? nil : bytes,
            itemCount: unreadable ? nil : count,
            permissionDenied: permissionDenied,
            complete: true
        )
        await cache.store(
            FolderSizeCache.Entry(
                bytes: update.bytes,
                itemCount: update.itemCount,
                permissionDenied: permissionDenied
            ),
            for: child.path
        )
        onProgress(update)
    }

    private static func volumeTitle(for url: URL, path: String) -> String {
        let values = try? url.resourceValues(forKeys: [.volumeNameKey])
        let name = values?.volumeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty {
            return name
        }
        if path == "/" {
            return "Загрузочный диск"
        }
        let component = url.lastPathComponent
        return component.isEmpty ? path : component
    }

    private static func readAllocated(_ url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
        return allocated(from: values)
    }

    private static func allocated(from values: URLResourceValues?) -> Int64? {
        guard let values else { return nil }
        if let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize {
            return Int64(size)
        }
        return 0
    }
}

enum FolderScanSession {
    static func run(
        children: [FolderSizeScanner.Child],
        volumeRoot: String,
        mounts: Set<String>,
        cache: FolderSizeCache,
        continuation: AsyncStream<RowUpdate>.Continuation
    ) async {
        if children.isEmpty {
            return
        }
        let limit = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
        await withTaskGroup(of: Void.self) { group in
            for child in children.prefix(limit) {
                group.addTask {
                    await runMeasure(
                        child: child,
                        volumeRoot: volumeRoot,
                        mounts: mounts,
                        cache: cache,
                        continuation: continuation
                    )
                }
            }
            var index = min(limit, children.count)
            while await group.next() != nil {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if index < children.count {
                    let child = children[index]
                    index += 1
                    group.addTask {
                        await runMeasure(
                            child: child,
                            volumeRoot: volumeRoot,
                            mounts: mounts,
                            cache: cache,
                            continuation: continuation
                        )
                    }
                }
            }
        }
    }

    private static func runMeasure(
        child: FolderSizeScanner.Child,
        volumeRoot: String,
        mounts: Set<String>,
        cache: FolderSizeCache,
        continuation: AsyncStream<RowUpdate>.Continuation
    ) async {
        let task = Task.detached(priority: .utility) {
            await FolderSizeScanner.measure(
                child: child,
                volumeRoot: volumeRoot,
                mounts: mounts,
                cache: cache
            ) { update in
                continuation.yield(update)
            }
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

enum ByteText {
    static func string(from bytes: Int64) -> String {
        var value = Double(bytes < 0 ? 0 : bytes)
        let units = ["Б", "КБ", "МБ", "ГБ", "ТБ", "ПБ"]
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        if index == 0 {
            return "\(Int(value.rounded())) \(units[0])"
        }
        return "\(number(value)) \(units[index])"
    }

    static func itemCount(_ count: Int) -> String {
        let digits = String(max(0, count))
        var result = ""
        for (offset, character) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % 3 == 0 {
                result.append("\u{00A0}")
            }
            result.append(character)
        }
        return result
    }

    private static func number(_ value: Double) -> String {
        if value >= 10 || abs(value - value.rounded()) < 0.05 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
    }
}
