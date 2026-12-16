#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
source "$ROOT_DIR/Scripts/app_bundle.sh"
APP_OUT="$(validate_app_path "${MONITORBAR_APP_DIR:-$ROOT_DIR/Agent MonitorBar.app}" "$ROOT_DIR" verify)"
TEST_BIN="$ROOT_DIR/.build/SwiftTests"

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

echo "1) Running Python local backend unit tests..."
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$ROOT_DIR/backend" python3 -m unittest discover -s "$ROOT_DIR/backend/tests" -v

echo "2) Compiling and running Agent MonitorBar Swift unit tests..."
mkdir -p "$ROOT_DIR/.build/ModuleCache"
swiftc \
  ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} \
  -module-cache-path "$ROOT_DIR/.build/ModuleCache" \
  -swift-version 6 \
  -target "${ARCH}-apple-macosx13.0" \
  -parse-as-library \
  -framework Foundation \
  -framework CoreGraphics \
  -framework AppKit \
  -framework SwiftUI \
  -framework ServiceManagement \
  -framework ApplicationServices \
  "$ROOT_DIR/Sources/Models.swift" \
  "$ROOT_DIR/Sources/MonitorState.swift" \
  "$ROOT_DIR/Sources/PanelClocks.swift" \
  "$ROOT_DIR/Sources/NavigationSafety.swift" \
  "$ROOT_DIR/Sources/EmbeddedBackend.swift" \
  "$ROOT_DIR/Sources/MenuPlacement.swift" \
  "$ROOT_DIR/Sources/MenuPanel.swift" \
  "$ROOT_DIR/Sources/MonitorClient.swift" \
  "$ROOT_DIR/Sources/MonitorStore.swift" \
  "$ROOT_DIR/Sources/AntigravityNavigator.swift" \
  "$ROOT_DIR/Sources/CodexNavigator.swift" \
  "$ROOT_DIR/Tests/SwiftTests.swift" \
  -o "$TEST_BIN"
for test_timezone in UTC Asia/Dhaka America/Los_Angeles; do
  TZ="$test_timezone" "$TEST_BIN"
done

echo "3) Running isolated shell bundle tests..."
/bin/bash "$ROOT_DIR/Tests/ShellTests.sh"

echo "4) Verifying built app bundle..."
if [[ -d "$APP_OUT" ]]; then
  verify_app_bundle "$APP_OUT"
  "$APP_OUT/Contents/MacOS/AgentMonitorBar" --self-check
  echo "App bundle verification passed: $APP_OUT"
else
  echo "Warning: $APP_OUT not found; run ./build.sh first."
  exit 1
fi
