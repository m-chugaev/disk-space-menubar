import AppKit
import SwiftUI

final class FolderSizeWindowController: NSWindowController, NSWindowDelegate {
    let model: FolderBrowserModel

    init() {
        let model = FolderBrowserModel()
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Размеры папок"
        window.minSize = NSSize(width: 680, height: 400)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.setFrameAutosaveName("FolderSizesWindow")
        window.center()
        super.init(window: window)
        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: FolderSizeView(model: model)
                .environment(\.locale, Locale(identifier: "ru_RU"))
        )
        model.onLocationChange = { [weak self] url in
            self?.window?.representedURL = url
        }
        model.startObservingVolumes()
    }

    required override init?(coder: NSCoder) {
        return nil
    }

    func show() {
        installMainMenuIfNeeded()
        NSApp.setActivationPolicy(.regular)
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        activate()
        DispatchQueue.main.async { [weak self] in
            self?.window?.makeKeyAndOrderFront(nil)
            self?.activate()
        }
        model.windowDidOpen()
    }

    func windowWillClose(_ notification: Notification) {
        model.windowDidClose()
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, !window.isVisible else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @objc func showFromMenu(_ sender: Any?) {
        show()
    }

    private func activate() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func installMainMenuIfNeeded() {
        guard NSApp.mainMenu == nil else { return }
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu(title: "Место на диске")
        let openItem = NSMenuItem(
            title: "Размеры папок…",
            action: #selector(showFromMenu(_:)),
            keyEquivalent: "o"
        )
        openItem.target = self
        appMenu.addItem(openItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            NSMenuItem(
                title: "Выйти",
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            )
        )
        appItem.submenu = appMenu
        NSApp.mainMenu = menu
    }
}
