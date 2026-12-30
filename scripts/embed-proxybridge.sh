#!/bin/bash
# Extract the signed helper, never run the installer or register the extension.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos
cache="$PROJECT_ROOT/build/dependencies"
mkdir -p "$cache"
pkg="$cache/ProxyBridge-v4.3.0.pkg"
hash=acc5c06c8a06ebe8d7ef99d3472bc0dbc2e15e7651c7a1191de81af668e457d2
url=https://github.com/InterceptSuite/ProxyBridge/releases/download/v4.3.0_Macos/ProxyBridge-v4.3.0-Universal-Installer.pkg
tmp="$(mktemp -d "$BUILD_DIR/bridge.XXXXXX")"
if [[ ! -f "$pkg" ]]; then
    curl --proto '=https' --proto-redir '=https' -fLsS --retry 3 --max-time 180 "$url" -o "$tmp/download.pkg"
    echo "$hash  $tmp/download.pkg" | shasum -a 256 -c -
    mv "$tmp/download.pkg" "$pkg"
fi
echo "$hash  $pkg" | shasum -a 256 -c -
echo '525ad01340fd97de6bef499c80f730aed28042d5387b2460f6626184ccb688cb  Resources/ProxyBridge-LICENSE.txt' | shasum -a 256 -c -
pkgutil --expand-full "$pkg" "$tmp/expanded"
original="$tmp/expanded/temp.pkg/Payload/ProxyBridge.app"
helper="$APP_PATH/Contents/Helpers/ProxyBridge.app"
mkdir -p "$APP_PATH/Contents/Helpers"
ditto "$original" "$helper"
diff -rq "$original" "$helper"
codesign --verify --strict --deep --all-architectures -R='anchor apple generic and identifier "com.interceptsuite.ProxyBridge" and certificate leaf[subject.OU] = "L4HJT32Z59"' "$helper"
cp Resources/ProxyBridge-LICENSE.txt "$APP_PATH/Contents/Resources/"
