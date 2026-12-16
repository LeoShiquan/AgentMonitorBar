#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$ROOT_DIR/Scripts/app_bundle.sh"

TMP_DIR="$(mktemp -d /tmp/agent-monitorbar-shelltest.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

# 1. Reject unsafe app paths
! validate_app_path "" "$ROOT_DIR" build 2>/dev/null
! validate_app_path "/Applications/Agent MonitorBar.app" "$ROOT_DIR" build 2>/dev/null
! validate_app_path "$TMP_DIR/not-an-app" "$ROOT_DIR" build 2>/dev/null
! validate_app_path "$TMP_DIR/../escape.app" "$ROOT_DIR" build 2>/dev/null

# 2. Accept safe build path
VALID="$(validate_app_path "$TMP_DIR/Test.app" "$ROOT_DIR" build)"
[[ "$VALID" == *.app ]]

# 3. Atomic publish rollback restores previous bundle on check failure
SRC_APP="$TMP_DIR/src.app"
DST_APP="$TMP_DIR/dst.app"
mkdir -p "$SRC_APP/Contents" "$DST_APP/Contents"
echo "new" > "$SRC_APP/Contents/version"
echo "old" > "$DST_APP/Contents/version"

fail_on_dst() {
  [[ "$1" != "$DST_APP" ]]
}
if publish_app_bundle "$SRC_APP" "$DST_APP" fail_on_dst 2>/dev/null; then
  echo "FAIL: publish_app_bundle should have failed and rolled back" >&2
  exit 1
fi
[[ "$(cat "$DST_APP/Contents/version")" == "old" ]]

echo "ShellTests passed."
