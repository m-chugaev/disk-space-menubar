import AppKit
import ServiceManagement
import UserNotifications

private let kThresholdKey = "thresholdGB"
private let kShowOnlyWhenLowKey = "showOnlyWhenLow"
private let kDefaultThresholdGB = 10
private let kBytesPerGB: Int64 = 1_000_000_000

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var timer: Timer?
    private var didNotifyLowSpace = false
    private var lastFree: Int64?
    private var lastTotal: Int64?
    private lazy var folderSizesWindow = FolderSizeWindowController()

    private var thresholdGB: Int {
        get {
            let value = UserDefaults.standard.object(forKey: kThresholdKey) as? Int
            return value ?? kDefaultThresholdGB
        }
        set { UserDefaults.standard.set(newValue, forKey: kThresholdKey) }
    }

    private var showOnlyWhenLow: Bool {
        get { UserDefaults.standard.bool(forKey: kShowOnlyWhenLowKey) }
        set { UserDefaults.standard.set(newValue, forKey: kShowOnlyWhenLowKey) }
    }

    private var thresholdBytes: Int64 {
        Int64(thresholdGB) * kBytesPerGB
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        menu.delegate = self
        statusItem = item

        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refresh()
            }
        }

        refresh()

        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
    }

    private func refresh() {
        if let capacity = readCapacity() {
            lastFree = capacity.free
            lastTotal = capacity.total
            updateStatusItem(free: capacity.free, total: capacity.total)
            notifyIfCrossedBelowThreshold(free: capacity.free)
        } else {
            lastFree = nil
            lastTotal = nil
            updateStatusItemUnavailable()
        }
        rebuildMenu()
    }

    private func readCapacity() -> (free: Int64, total: Int64)? {
        let url = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity
        else {
            return nil
        }
        return (free, Int64(total))
    }

    private func updateStatusItem(free: Int64, total: Int64) {
        guard let button = statusItem?.button else { return }
        let isLow = free < thresholdBytes
        let showTitle = isLow || !showOnlyWhenLow
        let title = formatBytes(free)

        button.image = statusImage(symbol: isLow ? "exclamationmark.triangle.fill" : "internaldrive")
        button.imagePosition = showTitle ? .imageLeading : .imageOnly
        button.contentTintColor = isLow ? NSColor.systemOrange : nil
        button.toolTip = "Свободно \(title) из \(formatBytes(total))"

        if showTitle, isLow {
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.menuBarFont(ofSize: 0)
                ]
            )
        } else {
            button.attributedTitle = NSAttributedString()
            button.title = showTitle ? title : ""
        }
    }

    private func updateStatusItemUnavailable() {
        guard let button = statusItem?.button else { return }
        button.image = statusImage(symbol: "internaldrive")
        button.imagePosition = .imageLeading
        button.contentTintColor = nil
        button.attributedTitle = NSAttributedString()
        button.title = "—"
        button.toolTip = "Не удалось определить свободное место"
    }

    private func statusImage(symbol: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    private func notifyIfCrossedBelowThreshold(free: Int64) {
        if free >= thresholdBytes {
            didNotifyLowSpace = false
            return
        }
        guard !didNotifyLowSpace else { return }

        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self else { return }
                guard !self.didNotifyLowSpace else { return }
                guard let current = self.lastFree, current < self.thresholdBytes else { return }

                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    self.sendLowSpaceNotification(free: current)
                case .notDetermined:
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                        DispatchQueue.main.async {
                            if granted {
                                self.sendLowSpaceNotification(free: current)
                            }
                        }
                    }
                default:
                    break
                }
            }
        }
    }

    private func sendLowSpaceNotification(free: Int64) {
        guard !didNotifyLowSpace else { return }
        didNotifyLowSpace = true

        let content = UNMutableNotificationContent()
        content.title = "Мало места на диске"
        content.body = "Осталось \(formatBytes(free)). Порог предупреждения — \(thresholdGB) ГБ."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "low-disk-space",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        let infoTitle: String
        if let free = lastFree, let total = lastTotal {
            infoTitle = "Свободно \(formatBytes(free)) из \(formatBytes(total))"
        } else {
            infoTitle = "Не удалось определить место"
        }
        let infoItem = NSMenuItem(title: infoTitle, action: nil, keyEquivalent: "")
        infoItem.isEnabled = false
        menu.addItem(infoItem)

        menu.addItem(.separator())

        let storageItem = NSMenuItem(
            title: "Открыть хранилище…",
            action: #selector(openStorage),
            keyEquivalent: ""
        )
        storageItem.target = self
        menu.addItem(storageItem)

        let folderSizesItem = NSMenuItem(
            title: "Размеры папок…",
            action: #selector(openFolderSizes),
            keyEquivalent: "o"
        )
        folderSizesItem.target = self
        menu.addItem(folderSizesItem)

        menu.addItem(.separator())

        let thresholdItem = NSMenuItem(title: "Порог предупреждения", action: nil, keyEquivalent: "")
        let thresholdMenu = NSMenu()
        for value in [5, 10, 20, 50] {
            let item = NSMenuItem(
                title: "\(value) ГБ",
                action: #selector(selectThreshold(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = value
            item.state = (value == thresholdGB) ? .on : .off
            thresholdMenu.addItem(item)
        }
        thresholdItem.submenu = thresholdMenu
        menu.addItem(thresholdItem)

        let onlyLowItem = NSMenuItem(
            title: "Показывать только при нехватке места",
            action: #selector(toggleShowOnlyWhenLow),
            keyEquivalent: ""
        )
        onlyLowItem.target = self
        onlyLowItem.state = showOnlyWhenLow ? .on : .off
        menu.addItem(onlyLowItem)

        let loginItem = NSMenuItem(
            title: "Запускать при входе",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Выйти", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func openFolderSizes() {
        folderSizesWindow.show()
    }

    @objc private func openStorage() {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.Storage",
            "x-apple.systempreferences:com.apple.Storage-Settings.extension"
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    @objc private func selectThreshold(_ sender: NSMenuItem) {
        thresholdGB = sender.tag
        refresh()
    }

    @objc private func toggleShowOnlyWhenLow() {
        showOnlyWhenLow.toggle()
        refresh()
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            activateApp()
            let alert = NSAlert()
            alert.messageText = "Не удалось изменить автозапуск"
            alert.informativeText = """
            \(error.localizedDescription)

            Переместите приложение в папку «Программы» или ~/Applications и попробуйте снова.
            """
            alert.alertStyle = .warning
            alert.addButton(withTitle: "ОК")
            alert.runModal()
        }
    }

    private func activateApp() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let gb = Double(bytes) / Double(kBytesPerGB)
        if gb >= 1000 {
            return "\(formatNumber(gb / 1000.0)) ТБ"
        }
        return "\(formatNumber(gb)) ГБ"
    }

    private func formatNumber(_ value: Double) -> String {
        if value >= 10 || abs(value - value.rounded()) < 0.05 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
