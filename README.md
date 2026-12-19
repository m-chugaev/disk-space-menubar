# Disk Space for macOS

A small macOS menu bar utility that shows free space on the startup disk, warns you when it drops below a chosen threshold, and includes a folder size browser.

![License: MIT](https://img.shields.io/badge/license-MIT-green)
![macOS](https://img.shields.io/badge/macOS-13%2B-lightgrey?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-AppKit%20%2B%20SwiftUI-F05138?logo=swift&logoColor=white)

The app's interface is in Russian. Menu labels below are shown as they appear in the app, with an English translation.

## Features

- **Free space in the menu bar**: a drive icon and the free space on the startup disk. The value comes from `volumeAvailableCapacityForImportantUsage`, the same measure Finder uses.
- **Low-space warning**: when free space falls below the threshold, the icon changes to a warning symbol and a notification is sent once. No further notifications are sent until free space rises above the threshold again.
- **Configurable threshold**: 5, 10, 20, or 50 GB (default 10 GB). The choice is saved.
- **Compact mode**: **Показывать только при нехватке места** (show only when space is low) keeps only the icon in the menu bar until free space drops below the threshold.
- **Storage settings shortcut**: **Открыть хранилище…** (open storage) opens the Storage pane in System Settings.
- **Folder size browser**: **Размеры папок…** (folder sizes, ⌘O) opens a window listing the contents of a folder with size, share of the folder, and item count, sorted by size.
- **Launch at login**: **Запускать при входе** uses `SMAppService`.
- **Automatic refresh**: free space is updated every minute and whenever the menu opens.

## Requirements

- macOS 13 or later
- Xcode or the Command Line Tools (`xcode-select --install`), which provide `swiftc`

No Homebrew packages or Xcode project are needed.

## Build and run

```bash
git clone https://github.com/m-chugaev/disk-space-menubar.git
cd disk-space-menubar
bash build.sh
```

`build.sh` compiles the Swift sources for the current architecture with a macOS 13 deployment target, creates `DiskSpace.app`, signs it ad hoc, and copies it to `~/Applications`. If the app is already running, the script asks you to quit it first and copy the new build manually.

```bash
open ~/Applications/DiskSpace.app
```

If Gatekeeper blocks the app, right-click it and choose **Open**, or remove the quarantine attribute:

```bash
xattr -cr ~/Applications/DiskSpace.app
open ~/Applications/DiskSpace.app
```

On first launch, macOS may ask for permission to send notifications. Allow it to receive low-space warnings.

## Menu

| Item | Description |
| --- | --- |
| **Свободно X из Y** | Free space out of the total disk capacity. |
| **Открыть хранилище…** | Opens the Storage pane in System Settings. |
| **Размеры папок…** (⌘O) | Opens the folder size browser. |
| **Порог предупреждения** | Warning threshold: 5, 10, 20, or 50 GB. |
| **Показывать только при нехватке места** | Shows the free-space figure only when it is below the threshold. |
| **Запускать при входе** | Starts the app at login. Keep the app in `~/Applications` so this works reliably. |
| **Выйти** (⌘Q) | Quits the app. |

## Folder size browser

While the window is open, the app appears in the Dock; after the window closes, only the menu bar icon remains.

- The toolbar has a disk picker (the startup disk by default), **Выбрать папку…** (choose folder), the current path with **Назад** (back), and **Обновить** (refresh).
- The list shows the direct contents of the current folder: icon, size, share of the folder, and number of items. Double-click a folder to open it. Each row has **Открыть** (open) and **Показать в Finder** (show in Finder) actions.
- Sizes are based on allocated size (`totalFileAllocatedSize`) and are calculated in the background, filling in as the scan progresses. Results are cached while the app is running, so returning to a folder is immediate.
- Symbolic links are skipped, and the scan does not cross into other mounted volumes.
- If a folder cannot be read, its size is shown as "—" with a hint about Full Disk Access.

## Uninstall

1. In the app menu, turn off **Запускать при входе** and choose **Выйти**.
2. Delete `~/Applications/DiskSpace.app`.

## Development

The GitHub Actions workflow [`.github/workflows/build.yml`](.github/workflows/build.yml) builds the app on `macos-15` for every push and pull request.

```
main.swift               Menu bar item, menu, thresholds, notifications, launch at login
FolderSizeWindow.swift   Folder size browser window
FolderSizeView.swift     SwiftUI view for the folder list
FolderBrowserModel.swift Navigation and list model
FolderSizeScanner.swift  Background size calculation and cache
build.sh                 Build, sign, and install script
```

## Contributing

Issues and pull requests are welcome. Make sure `bash build.sh` succeeds before submitting a change.

## License

[MIT](LICENSE) © 2026 Mikhail Chugaev
