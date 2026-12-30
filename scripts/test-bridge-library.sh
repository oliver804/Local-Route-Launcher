#!/bin/bash
# Offline checks for the macOS routing layer. --render adds GUI previews
# with isolated preferences. Neither mode registers a network extension.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_macos
out=build/routing
mkdir -p "$out"
flags=("${COMMON_SWIFT_FLAGS[@]}" -module-cache-path "$BUILD_DIR/module-cache" -target "$HOST_ARCH-apple-macosx14.0" -parse-as-library -whole-module-optimization -D EMBEDDED_BRIDGE)
swiftc "${flags[@]}" -D PROXY_LIBRARY -D RENDER_PREVIEWS "${RELEASE_SOURCES[@]}" Tests/Routing/LibraryCheck.swift -o "$out/check"
"$out/check" "$@"
python3 -B Tests/Routing/check-switch.py "$out/check"
swiftc "${flags[@]}" "${ROUTING_SOURCES[@]}" Tests/Routing/BridgeCheck.swift -o "$out/bridge-check"
python3 -B Tests/Routing/check-native.py "$out/bridge-check"
