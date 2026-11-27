#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="DiskSpace"
APP_DIR="$ROOT/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
INSTALL_DIR="${HOME}/Applications"
INSTALL_APP="$INSTALL_DIR/${APP_NAME}.app"

SWIFTC="${SWIFTC:-}"
if [[ -z "$SWIFTC" ]]; then
  if command -v xcrun >/dev/null 2>&1; then
    SWIFTC="$(xcrun --find swiftc 2>/dev/null || true)"
  fi
fi
if [[ -z "$SWIFTC" ]] && command -v swiftc >/dev/null 2>&1; then
  SWIFTC="$(command -v swiftc)"
fi

if [[ -z "$SWIFTC" || ! -x "$SWIFTC" ]]; then
  echo "Не найден swiftc. Установите Xcode или Command Line Tools:"
  echo "  xcode-select --install"
  exit 1
fi

ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macos13.0"

SDK_PATH=""
if command -v xcrun >/dev/null 2>&1; then
  SDK_PATH="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
fi

echo "Сборка ${APP_NAME}.app (цель ${TARGET})…"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"

cat > "$CONTENTS/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>ru</string>
	<key>CFBundleDisplayName</key>
	<string>Место на диске</string>
	<key>CFBundleExecutable</key>
	<string>DiskSpace</string>
	<key>CFBundleIdentifier</key>
	<string>com.mikhail-chugaev.diskspace</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Место на диске</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSUserNotificationsUsageDescription</key>
	<string>Уведомление, когда на диске остаётся мало места.</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$CONTENTS/PkgInfo"

shopt -s nullglob
SWIFT_SOURCES=( "$ROOT"/*.swift )
if [[ ${#SWIFT_SOURCES[@]} -eq 0 ]]; then
  echo "Не найдены исходники Swift."
  exit 1
fi

SWIFT_CMD=("$SWIFTC" -O -target "$TARGET")
if [[ -n "$SDK_PATH" ]]; then
  SWIFT_CMD+=(-sdk "$SDK_PATH")
fi
SWIFT_CMD+=( "${SWIFT_SOURCES[@]}" )
SWIFT_CMD+=(
  -o "$MACOS_DIR/$APP_NAME"
  -framework AppKit
  -framework SwiftUI
  -framework Combine
  -framework UserNotifications
  -framework ServiceManagement
)
"${SWIFT_CMD[@]}"

if command -v codesign >/dev/null 2>&1; then
  codesign -s - --force --deep --timestamp=none "$APP_DIR"
  echo "Подписано ad-hoc подписью."
else
  echo "Предупреждение: codesign не найден, приложение останется без подписи."
fi

echo "Готово: $APP_DIR"

mkdir -p "$INSTALL_DIR"
if pgrep -x "$APP_NAME" >/dev/null; then
  echo "Приложение сейчас запущено — закройте его через меню «Выйти», затем скопируйте вручную:"
  echo "  cp -R \"$APP_DIR\" \"$INSTALL_DIR/\""
  echo "Или запустите из папки сборки:"
  echo "  open \"$APP_DIR\""
else
  rm -rf "$INSTALL_APP"
  cp -R "$APP_DIR" "$INSTALL_APP"
  echo "Скопировано в $INSTALL_APP"
  echo "Запуск: open \"$INSTALL_APP\""
fi
