#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
source "$ROOT_DIR/Scripts/app_bundle.sh"
APP_SRC="$(validate_app_path "${MONITORBAR_APP_DIR:-$ROOT_DIR/Agent MonitorBar.app}" "$ROOT_DIR" build)"
APP_DST="/Applications/Agent MonitorBar.app"

FORCE_RESET_TCC=0
for arg in "$@"; do
  case "$arg" in
    --reset-tcc)
      FORCE_RESET_TCC=1
      ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--reset-tcc]" >&2
      exit 2
      ;;
  esac
done

get_cdhash() {
  local target="$1"
  if [[ ! -d "$target" ]]; then
    return 0
  fi
  codesign -dvvv "$target" 2>&1 | sed -n 's/^CDHash=//p' | head -n 1 || true
}

is_adhoc_signed() {
  local target="$1"
  if [[ ! -d "$target" ]]; then
    return 1
  fi
  local info
  info="$(codesign -dvvv "$target" 2>&1 || true)"
  [[ "$info" == *"Signature=adhoc"* ]]
}

OLD_CDHASH=""
OLD_WAS_ADHOC=0
if [[ -d "$APP_DST" ]]; then
  OLD_CDHASH="$(get_cdhash "$APP_DST")"
  if is_adhoc_signed "$APP_DST"; then
    OLD_WAS_ADHOC=1
  fi
fi

echo "==> 1) Building Agent MonitorBar.app..."
MONITORBAR_APP_DIR="$APP_SRC" "$ROOT_DIR/build.sh"

echo "==> 2) Running Agent MonitorBar test suite..."
MONITORBAR_APP_DIR="$APP_SRC" "$ROOT_DIR/test.sh"

NEW_CDHASH="$(get_cdhash "$APP_SRC")"
if [[ -z "$NEW_CDHASH" ]]; then
  echo "ERROR: failed to read CDHash from $APP_SRC" >&2
  exit 1
fi

finish_install() {
  DID_RESET_TCC=0
  if [[ "$FORCE_RESET_TCC" -eq 1 ]] || { [[ "$OLD_WAS_ADHOC" -eq 1 ]] && [[ -n "$OLD_CDHASH" ]] && [[ "$OLD_CDHASH" != "$NEW_CDHASH" ]]; }; then
    echo "==> 4) Resetting Accessibility TCC entry for $BUNDLE_ID..."
    /usr/bin/tccutil reset Accessibility "$BUNDLE_ID" || return 1
    DID_RESET_TCC=1
  else
    echo "==> 4) Keeping existing Accessibility TCC entry."
  fi

  echo "==> 5) Launching $APP_DST..."
  open -g "$APP_DST" || return 1
  sleep 0.6 || return 1

  if [[ "$DID_RESET_TCC" -eq 1 ]]; then
    echo "Notice: Accessibility TCC was reset. Re-enable Agent MonitorBar in System Settings -> Privacy & Security -> Accessibility."
    if [[ "${MONITORBAR_NO_OPEN_SETTINGS:-0}" != "1" ]]; then
      open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
    fi
  fi
}

verify_install_candidate() {
  verify_app_bundle "$1" || return 1
  [[ "$(get_cdhash "$1")" == "$NEW_CDHASH" ]] || {
    echo 'ERROR: installed CDHash differs from the tested source' >&2; return 1;
  }
  "$1/Contents/MacOS/AgentMonitorBar" --self-check || return 1
  if [[ "$1" == "$APP_DST" ]]; then finish_install || return 1; fi
}

echo "==> 3) Stopping running Agent MonitorBar and installing..."
pkill -x AgentMonitorBar || true
sleep 0.3
publish_app_bundle "$APP_SRC" "$APP_DST" verify_install_candidate
echo "Installed & verified matching CDHash: $NEW_CDHASH"
