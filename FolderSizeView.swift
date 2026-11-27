import SwiftUI

struct FolderSizeView: View {
    @ObservedObject var model: FolderBrowserModel

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            content
            if model.showsPermissionHint {
                Divider()
                permissionBanner
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("Диск", selection: volumeSelection) {
                    ForEach(model.volumes) { volume in
                        Text(volume.name).tag(volume.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 220)
                .accessibilityLabel("Диск")

                Button("Выбрать папку…", action: model.chooseFolder)

                Spacer(minLength: 8)

                if model.isScanning {
                    ProgressView()
                        .controlSize(.small)
                }

                Button(action: model.refresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Обновить")
                .accessibilityLabel("Обновить")
                .keyboardShortcut("r", modifiers: .command)
            }

            HStack(spacing: 6) {
                Button(action: model.goUp) {
                    Image(systemName: "chevron.backward")
                }
                .buttonStyle(.borderless)
                .disabled(!model.canGoUp)
                .help("Назад")
                .accessibilityLabel("Назад")
                .keyboardShortcut(.upArrow, modifiers: .command)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(model.breadcrumbs) { crumb in
                            if !crumb.isLast {
                                Button(crumb.title) {
                                    model.navigate(to: crumb.url)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(crumb.title)
                                    .lineLimit(1)
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                }
                .frame(height: 22)

                Spacer(minLength: 8)

                Text(model.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var volumeSelection: Binding<String> {
        Binding(
            get: { model.selectedVolumePath },
            set: { model.userSelectedVolume($0) }
        )
    }

    @ViewBuilder
    private var content: some View {
        if model.rows.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Text(emptyTitle)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(model.rows) { row in
                            FolderEntryRow(
                                row: row,
                                fraction: model.fraction(for: row),
                                onOpenFolder: { model.navigate(to: row.url) },
                                onOpen: { model.openItem(row) },
                                onReveal: { model.revealItem(row) }
                            )
                        }
                    } header: {
                        columnHeader
                            .background(Color(nsColor: .windowBackgroundColor))
                    }
                }
            }
        }
    }

    private var emptyTitle: String {
        if model.listingUnreadable {
            return "Нет доступа к этой папке"
        }
        return model.isScanning ? "Чтение…" : "Папка пуста"
    }

    private var columnHeader: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 16, height: 1)
            Text("Имя")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Доля")
                .frame(width: FolderColumns.bar, alignment: .leading)
            Text("Размер")
                .frame(width: FolderColumns.size, alignment: .trailing)
            Text("Объекты")
                .frame(width: FolderColumns.count, alignment: .trailing)
            Color.clear.frame(width: FolderColumns.action, height: 1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var permissionBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.secondary)
            Text("Некоторые элементы недоступны. Чтобы увидеть их размер, нужен полный доступ к диску.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Полный доступ к диску…", action: model.openFullDiskAccessSettings)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

private enum FolderColumns {
    static let bar: CGFloat = 96
    static let size: CGFloat = 96
    static let count: CGFloat = 72
    static let action: CGFloat = 28
}

private struct FolderEntryRow: View {
    let row: FolderRow
    let fraction: Double
    let onOpenFolder: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(nsImage: row.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 16, height: 16)
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                shareBar
                sizeLabel
                countLabel
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if row.isDirectory {
                    onOpenFolder()
                }
            }

            Menu {
                Button("Открыть", action: onOpen)
                Button("Показать в Finder", action: onReveal)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 16, height: 16)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: FolderColumns.action, height: 18)
            .accessibilityLabel("Действия")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(isHovered ? Color.primary.opacity(0.06) : Color.clear)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Открыть", action: onOpen)
            Button("Показать в Finder", action: onReveal)
        }
        .help(row.url.path)
        .accessibilityLabel("\(row.name), \(sizeText)")
    }

    private var shareBar: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.08))
            Capsule()
                .fill(Color.accentColor)
                .frame(width: FolderColumns.bar * max(0, min(1, fraction)))
        }
        .frame(width: FolderColumns.bar, height: 8)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var sizeLabel: some View {
        if !row.complete && row.bytes == nil && !row.permissionDenied {
            ProgressView()
                .controlSize(.small)
                .frame(width: FolderColumns.size, alignment: .trailing)
        } else {
            Text(sizeText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(row.permissionDenied && row.bytes == nil ? .secondary : .primary)
                .frame(width: FolderColumns.size, alignment: .trailing)
                .lineLimit(1)
        }
    }

    private var countLabel: some View {
        Text(countText)
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: FolderColumns.count, alignment: .trailing)
            .lineLimit(1)
    }

    private var sizeText: String {
        if row.permissionDenied && row.bytes == nil {
            return "—"
        }
        guard let bytes = row.bytes else {
            return "…"
        }
        return ByteText.string(from: bytes)
    }

    private var countText: String {
        guard row.isDirectory else { return "—" }
        guard let itemCount = row.itemCount else {
            return row.complete ? "—" : "…"
        }
        return ByteText.itemCount(itemCount)
    }
}
