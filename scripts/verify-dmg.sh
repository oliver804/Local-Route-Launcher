#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos
MOUNT_DIR="$(mktemp -d "$PROJECT_ROOT/build/mount.XXXXXX")"
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT_DIR" "$RELEASE_DIR/$DMG_NAME"
trap 'hdiutil detach "$MOUNT_DIR"' EXIT
MOUNTED_APP="$MOUNT_DIR/Local Route Launcher.app"
test -x "$MOUNTED_APP/Contents/MacOS/LocalRouteLauncher"
test "$(lipo -archs "$MOUNTED_APP/Contents/MacOS/LocalRouteLauncher")" = "$MACOS_ARCH"
test "$(readlink "$MOUNT_DIR/Applications")" = "/Applications"
test -f "$MOUNT_DIR/安装说明.txt"
test -f "$MOUNT_DIR/Installation.txt"
test -f "$MOUNT_DIR/LICENSE"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$MOUNTED_APP/Contents/Info.plist")" = "$PROJECT_VERSION"
codesign --verify --deep --strict "$MOUNTED_APP"
cmp "$APP_PATH/Contents/MacOS/LocalRouteLauncher" "$MOUNTED_APP/Contents/MacOS/LocalRouteLauncher"
ICON_FILE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$MOUNTED_APP/Contents/Info.plist")"
cmp "$APP_PATH/Contents/Resources/$ICON_FILE" "$MOUNTED_APP/Contents/Resources/$ICON_FILE"
helper=Contents/Helpers/ProxyBridge.app
ext=Contents/Library/SystemExtensions/com.interceptsuite.ProxyBridge.extension.systemextension
diff -rq "$APP_PATH/$helper" "$MOUNTED_APP/$helper"
for part in "$MOUNTED_APP/$helper" "$MOUNTED_APP/$helper/$ext"; do
    codesign --verify --strict --all-architectures -R='anchor apple generic and certificate leaf[subject.OU] = "L4HJT32Z59"' "$part"
done
cmp Resources/ProxyBridge-LICENSE.txt "$MOUNTED_APP/Contents/Resources/ProxyBridge-LICENSE.txt"
python3 scripts/privacy-check.py --bundle "$MOUNTED_APP"
swiftc "${HOST_SWIFT_FLAGS[@]}" scripts/verify-icon.swift -o "$BUILD_DIR/verify-icon"
if [[ "${SKIP_SYSTEM_ICON_CHECK:-0}" == 1 ]]; then
  # Hosted CI runners may have no interactive icon service. Keep structural validation enabled.
  "$BUILD_DIR/verify-icon" "$MOUNTED_APP" --structural
else
  "$BUILD_DIR/verify-icon" "$MOUNTED_APP" "$BUILD_DIR/verified-dmg-icon.png"
fi
python3 scripts/checksums.py --verify
echo "PASS: $MACOS_ARCH DMG, version, signature, icon, privacy checks and installation contents."
