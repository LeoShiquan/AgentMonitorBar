#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
source "$ROOT_DIR/Scripts/app_bundle.sh"
APP_OUT="$(validate_app_path "${MONITORBAR_APP_DIR:-$ROOT_DIR/Agent MonitorBar.app}" "$ROOT_DIR" build)"
BUILD_DIR="$ROOT_DIR/.build"
STAGED_APP="$BUILD_DIR/staging/Agent MonitorBar.app"
[[ ! -L "$BUILD_DIR" && ! -L "$BUILD_DIR/staging" ]] || { echo 'ERROR: staging must not be a symlink' >&2; exit 1; }
mkdir -p "$BUILD_DIR"
mkdir "$BUILD_DIR/build.lock" 2>/dev/null || { echo 'ERROR: another build owns .build/build.lock' >&2; exit 1; }
trap 'rmdir "$BUILD_DIR/build.lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
rm -rf -- "$STAGED_APP"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources/backend" "$BUILD_DIR/ModuleCache"

SWIFT_SOURCES=(
  "$ROOT_DIR/Sources/Models.swift"
  "$ROOT_DIR/Sources/MonitorState.swift"
  "$ROOT_DIR/Sources/PanelClocks.swift"
  "$ROOT_DIR/Sources/NavigationSafety.swift"
  "$ROOT_DIR/Sources/EmbeddedBackend.swift"
  "$ROOT_DIR/Sources/MonitorClient.swift"
  "$ROOT_DIR/Sources/MenuPlacement.swift"
  "$ROOT_DIR/Sources/MenuPanel.swift"
  "$ROOT_DIR/Sources/AntigravityNavigator.swift"
  "$ROOT_DIR/Sources/CodexNavigator.swift"
  "$ROOT_DIR/Sources/MonitorStore.swift"
  "$ROOT_DIR/Sources/Views.swift"
  "$ROOT_DIR/Sources/Main.swift"
)

SDK_ARGS=()
if [[ -n "${MONITORBAR_SDK:-}" ]]; then
  SDK_ARGS=(-sdk "$MONITORBAR_SDK")
elif [[ ! -e /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib ]] && [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]]; then
  SDK_ARGS=(-sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk)
fi

ARCH="$(uname -m)"
if [[ "$ARCH" != "arm64" && "$ARCH" != "x86_64" ]]; then
  ARCH="arm64"
fi

echo "Generating AppIcon.icns..."
ICON_PNG="$BUILD_DIR/AppIcon-1024.png"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
ICNS_PATH="$BUILD_DIR/AppIcon.icns"
swift -module-cache-path "$BUILD_DIR/ModuleCache" ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} "$ROOT_DIR/Scripts/make_icon.swift" "$ICON_PNG"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
sips -z 16 16     "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32     "$ICON_PNG" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
sips -z 32 32     "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
sips -z 64 64     "$ICON_PNG" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128   "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256   "$ICON_PNG" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
sips -z 512 512   "$ICON_PNG" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$ICON_PNG" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
cp "$ICON_PNG" "$ICONSET_DIR/icon_512x512@2x.png"
swift -module-cache-path "$BUILD_DIR/ModuleCache" ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} \
  "$ROOT_DIR/Scripts/pack_icon.swift" "$ICONSET_DIR" "$ICNS_PATH"
cp "$ICNS_PATH" "$STAGED_APP/Contents/Resources/AppIcon.icns"

echo "Bundling zero-dependency local Python backend & HUD wall..."
rsync -a --exclude '__pycache__' --exclude '*.pyc' --exclude '.DS_Store' \
  "$ROOT_DIR/backend/agent_monitor" "$STAGED_APP/Contents/Resources/backend/"

echo "Compiling Agent MonitorBar (Swift 6, ${ARCH}-apple-macosx13.0)..."
swiftc \
  ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} \
  -module-cache-path "$BUILD_DIR/ModuleCache" \
  -O \
  -swift-version 6 \
  -target "${ARCH}-apple-macosx13.0" \
  -parse-as-library \
  -framework AppKit \
  -framework ApplicationServices \
  -framework SwiftUI \
  -framework ServiceManagement \
  "${SWIFT_SOURCES[@]}" \
  -o "$STAGED_APP/Contents/MacOS/AgentMonitorBar"

cat > "$STAGED_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>Agent MonitorBar</string>
  <key>CFBundleDisplayName</key>
  <string>Agent MonitorBar</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key>
  <string>AgentMonitorBar</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon.icns</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
PLIST

SIGN_ID="${MONITORBAR_SIGN_IDENTITY:--}"
codesign --force --deep --identifier "$BUNDLE_ID" --sign "$SIGN_ID" "$STAGED_APP"
verify_app_bundle "$STAGED_APP"
publish_app_bundle "$STAGED_APP" "$APP_OUT" verify_app_bundle
echo "Built: $APP_OUT"
