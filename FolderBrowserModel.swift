import AppKit
import Combine

struct FolderCrumb: Identifiable {
    let url: URL
    let title: String
    let isLast: Bool

    var id: String { url.path }
}

struct FolderRow: Identifiable {
    let id: String
    let url: URL
    let name: String
    let isDirectory: Bool
    let icon: NSImage
    var bytes: Int64?
    var itemCount: Int?
    var permissionDenied: Bool
    var complete: Bool
}

@MainActor
final class FolderBrowserModel: ObservableObject {
    @Published private(set) var volumes: [VolumeChoice] = []
    @Published private(set) var rows: [FolderRow] = []
    @Published private(set) var currentURL: URL
    @Published var selectedVolumePath: String
    @Published private(set) var isScanning = false
    @Published private(set) var listingUnreadable = false
    @Published private(set) var showsPermissionHint = false

    var onLocationChange: ((URL) -> Void)?

    private let cache = FolderSizeCache()
    private let volumeObservers = VolumeObserverBag()
    private var pageCache: [String: [FolderRow]] = [:]
    private var scanTask: Task<Void, Never>?
    private var generation = UUID()
    private var loadedPath: String?
    private var currentVolumeRoot = "/"
    private var isWindowVisible = false

    init() {
        let root = URL(fileURLWithPath: "/")
        currentURL = root
        selectedVolumePath = "/"
        volumes = FolderSizeScanner.mountedVolumes()
    }

    func startObservingVolumes() {
        volumeObservers.install { [weak self] in
            Task { @MainActor in
                self?.volumesChanged()
            }
        }
    }

    var canGoUp: Bool {
        breadcrumbs.count > 1
    }

    var breadcrumbs: [FolderCrumb] {
        let mounts = FolderSizeScanner.allMountPaths()
        let rootPath = FolderSizeScanner.volumeRoot(for: currentURL, mounts: mounts)
        var chain: [URL] = []
        var cursor = currentURL.standardizedFileURL
        var steps = 0
        while steps < 64 {
            chain.append(cursor)
            if cursor.path == rootPath {
                break
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path {
                break
            }
            cursor = parent
            steps += 1
        }
        chain.reverse()
        let rootName = volumes.first(where: { $0.id == rootPath })?.name
            ?? (rootPath == "/" ? "Загрузочный диск" : URL(fileURLWithPath: rootPath).lastPathComponent)
        return chain.enumerated().map { index, url in
            let title = index == 0 ? rootName : url.lastPathComponent
            return FolderCrumb(url: url, title: title.isEmpty ? url.path : title, isLast: index == chain.count - 1)
        }
    }

    var totalBytes: Int64 {
        rows.reduce(0) { $0 + ($1.bytes ?? 0) }
    }

    var statusText: String {
        if listingUnreadable {
            return "Не удалось прочитать папку"
        }
        if rows.isEmpty {
            return isScanning ? "Чтение…" : "Папка пуста"
        }
        let objects = rows.count
        let size = ByteText.string(from: totalBytes)
        let summary = "\(objects) \(Self.objectWord(objects)) · \(size)"
        return isScanning ? "Подсчёт… \(summary)" : summary
    }

    func fraction(for row: FolderRow) -> Double {
        let total = totalBytes
        guard total > 0, let bytes = row.bytes, bytes > 0 else { return 0 }
        return min(1, Double(bytes) / Double(total))
    }

    func windowDidOpen() {
        isWindowVisible = true
        let available = refreshVolumeList()
        if loadedPath == nil || !available {
            navigate(to: URL(fileURLWithPath: "/"))
            return
        }
        if rows.contains(where: { !$0.complete }) {
            startLoad(usePageCache: true)
        }
    }

    func windowDidClose() {
        isWindowVisible = false
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    func navigate(to url: URL) {
        currentURL = url.standardizedFileURL
        let mounts = FolderSizeScanner.allMountPaths()
        currentVolumeRoot = FolderSizeScanner.volumeRoot(for: currentURL, mounts: mounts)
        _ = refreshVolumeList()
        onLocationChange?(currentURL)
        startLoad(usePageCache: true)
    }

    func goUp() {
        let crumbs = breadcrumbs
        guard crumbs.count >= 2 else { return }
        navigate(to: crumbs[crumbs.count - 2].url)
    }

    func userSelectedVolume(_ path: String) {
        guard path != currentVolumeRoot, let volume = volumes.first(where: { $0.id == path }) else { return }
        let url = volume.url
        Task { @MainActor in
            self.navigate(to: url)
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.prompt = "Выбрать"
        panel.message = "Выберите папку, размеры которой нужно посмотреть"
        panel.directoryURL = currentURL
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.navigate(to: url)
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else if panel.runModal() == .OK {
            finish(.OK)
        }
    }

    func refresh() {
        guard refreshVolumeList() else {
            navigate(to: URL(fileURLWithPath: "/"))
            return
        }
        let path = currentURL.standardizedFileURL.path
        let token = UUID()
        generation = token
        scanTask?.cancel()
        let preserving = volumes.map(\.id)
        Task {
            await cache.invalidate(under: path, preserving: preserving)
            guard self.isWindowVisible, self.generation == token, self.currentURL.standardizedFileURL.path == path else { return }
            self.invalidatePages(under: path, preserving: preserving)
            self.startLoad(usePageCache: false)
        }
    }

    func openItem(_ row: FolderRow) {
        NSWorkspace.shared.open(row.url)
    }

    func revealItem(_ row: FolderRow) {
        NSWorkspace.shared.activateFileViewerSelecting([row.url])
    }

    func openFullDiskAccessSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
        ]
        for string in urls {
            guard let url = URL(string: string) else { continue }
            if NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private func volumesChanged() {
        guard loadedPath != nil else { return }
        if !refreshVolumeList() {
            navigate(to: URL(fileURLWithPath: "/"))
        }
    }

    @discardableResult
    private func refreshVolumeList() -> Bool {
        volumes = FolderSizeScanner.mountedVolumes()
        let mounts = FolderSizeScanner.allMountPaths()
        if !mounts.contains(currentVolumeRoot) {
            return false
        }
        let root = FolderSizeScanner.volumeRoot(for: currentURL, mounts: mounts)
        if !volumes.contains(where: { $0.id == root }) {
            let url = URL(fileURLWithPath: root)
            let name = root == "/" ? "Загрузочный диск" : url.lastPathComponent
            volumes.append(VolumeChoice(url: url, name: name.isEmpty ? root : name))
        }
        if selectedVolumePath != root {
            selectedVolumePath = root
        }
        currentVolumeRoot = root
        return true
    }

    private func startLoad(usePageCache: Bool) {
        scanTask?.cancel()
        generation = UUID()
        let generation = self.generation
        let url = currentURL.standardizedFileURL
        let path = url.path
        let mounts = FolderSizeScanner.allMountPaths()
        let volumeRoot = FolderSizeScanner.volumeRoot(for: url, mounts: mounts)
        currentVolumeRoot = volumeRoot

        if usePageCache, let page = pageCache[path] {
            listingUnreadable = false
            showsPermissionHint = page.contains { $0.permissionDenied }
            isScanning = false
            rows = page
            loadedPath = path
            return
        }

        listingUnreadable = false
        showsPermissionHint = false
        isScanning = true
        rows = []

        let cache = self.cache
        scanTask = Task { @MainActor [weak self] in
            let listed = await Task.detached {
                FolderSizeScanner.listChildren(of: url, volumeRoot: volumeRoot, mounts: mounts)
            }.value
            guard let self, !Task.isCancelled, self.generation == generation else { return }

            if listed.unreadable {
                self.listingUnreadable = true
                self.showsPermissionHint = true
                self.isScanning = false
                self.rows = []
                self.loadedPath = path
                self.pageCache.removeValue(forKey: path)
                return
            }

            let cached = await cache.entries(for: listed.children.map(\.path))
            guard !Task.isCancelled, self.generation == generation else { return }

            var pending: [FolderSizeScanner.Child] = []
            var built: [FolderRow] = []
            built.reserveCapacity(listed.children.count)
            for child in listed.children {
                let icon = NSWorkspace.shared.icon(forFile: child.url.path)
                if let entry = cached[child.path] {
                    built.append(
                        FolderRow(
                            id: child.path,
                            url: child.url,
                            name: child.name,
                            isDirectory: child.isDirectory,
                            icon: icon,
                            bytes: entry.bytes,
                            itemCount: entry.itemCount,
                            permissionDenied: entry.permissionDenied,
                            complete: true
                        )
                    )
                } else {
                    built.append(
                        FolderRow(
                            id: child.path,
                            url: child.url,
                            name: child.name,
                            isDirectory: child.isDirectory,
                            icon: icon,
                            bytes: nil,
                            itemCount: nil,
                            permissionDenied: false,
                            complete: false
                        )
                    )
                    pending.append(child)
                }
            }
            built.sort(by: Self.rowSort)
            self.loadedPath = path
            self.publish(built, generation: generation, path: path)
            guard !pending.isEmpty, self.generation == generation else { return }

            let childrenToScan = pending
            let (stream, continuation) = AsyncStream<RowUpdate>.makeStream()
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    var batch: [String: RowUpdate] = [:]
                    var lastApply = Date.distantPast
                    for await update in stream {
                        if Task.isCancelled || self.generation != generation {
                            continue
                        }
                        batch[update.path] = update
                        let now = Date()
                        if now.timeIntervalSince(lastApply) >= 0.15 {
                            self.apply(batch, generation: generation, path: path)
                            batch.removeAll(keepingCapacity: true)
                            lastApply = now
                        }
                    }
                    if !batch.isEmpty {
                        self.apply(batch, generation: generation, path: path)
                    }
                }
                group.addTask {
                    defer { continuation.finish() }
                    await FolderScanSession.run(
                        children: childrenToScan,
                        volumeRoot: volumeRoot,
                        mounts: mounts,
                        cache: cache,
                        continuation: continuation
                    )
                }
            }
        }
    }

    private func apply(_ batch: [String: RowUpdate], generation: UUID, path: String) {
        guard self.generation == generation, currentURL.standardizedFileURL.path == path else { return }
        guard !batch.isEmpty else { return }
        var next = rows
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(next.count)
        for (index, row) in next.enumerated() {
            indexByID[row.id] = index
        }
        for update in batch.values {
            guard let index = indexByID[update.path] else { continue }
            next[index].bytes = update.bytes
            next[index].itemCount = update.itemCount
            next[index].permissionDenied = update.permissionDenied
            next[index].complete = update.complete
        }
        next.sort(by: Self.rowSort)
        publish(next, generation: generation, path: path)
    }

    private func publish(_ next: [FolderRow], generation: UUID, path: String) {
        guard self.generation == generation, currentURL.standardizedFileURL.path == path else { return }
        rows = next
        let scanning = next.contains { !$0.complete }
        if isScanning != scanning {
            isScanning = scanning
        }
        let hint = listingUnreadable || next.contains { $0.permissionDenied }
        if showsPermissionHint != hint {
            showsPermissionHint = hint
        }
        if !scanning && !listingUnreadable {
            pageCache[path] = next
        }
    }

    private func invalidatePages(under path: String, preserving: [String]) {
        pageCache = pageCache.filter { key, _ in
            !PathScope.shouldDrop(key, under: path, preserving: preserving)
        }
    }

    private static func rowSort(_ lhs: FolderRow, _ rhs: FolderRow) -> Bool {
        let left = lhs.bytes ?? -1
        let right = rhs.bytes ?? -1
        if left != right {
            return left > right
        }
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order != .orderedSame {
            return order == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    private static func objectWord(_ count: Int) -> String {
        let tail = count % 100
        if tail >= 11 && tail <= 14 {
            return "объектов"
        }
        switch count % 10 {
        case 1:
            return "объект"
        case 2, 3, 4:
            return "объекта"
        default:
            return "объектов"
        }
    }
}

private final class VolumeObserverBag {
    private var tokens: [NSObjectProtocol] = []

    func install(onChange: @escaping @Sendable () -> Void) {
        guard tokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                onChange()
            }
            tokens.append(token)
        }
    }

    func removeAll() {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens {
            center.removeObserver(token)
        }
        tokens.removeAll()
    }

    deinit {
        removeAll()
    }
}
