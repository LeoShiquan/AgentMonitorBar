#!/bin/bash
# Shared by build/test/install. Compatible with macOS system Bash 3.2.

BUNDLE_ID="${AGENT_MONITORBAR_BUNDLE_ID:-io.github.agentmonitorbar.app}"

validate_app_path() {
  local raw="$1" project="$2" mode="${3:-verify}" parent leaf resolved suffix
  [[ -n "$raw" ]] || { echo 'ERROR: empty app path' >&2; return 1; }
  case "$raw" in /*) ;; *) raw="$PWD/$raw" ;; esac
  while [[ "$raw" == */ && "$raw" != / ]]; do raw="${raw%/}"; done
  case "$raw/" in *'/../'*|*'/./'*) echo 'ERROR: app path contains dot components' >&2; return 1 ;; esac
  if [[ "$mode" == build ]]; then
    case "$raw" in /Applications|/Applications/*|/System/*|/Library/*|/usr/*|/bin/*|/sbin/*)
      echo 'ERROR: build output must not be a system installation path' >&2; return 1 ;;
    esac
  fi
  leaf="${raw##*/}"
  [[ "$leaf" == ?*.app && "$leaf" != .app && ! -L "$raw" ]] || {
    echo 'ERROR: output must be a real, named .app directory (no symlink)' >&2; return 1;
  }
  [[ ! -e "$raw" || -d "$raw" ]] || { echo 'ERROR: app path is not a directory' >&2; return 1; }
  parent="${raw%/*}"; suffix=""
  while [[ ! -d "$parent" ]]; do
    [[ ! -e "$parent" && ! -L "$parent" && "$parent" != / ]] || return 1
    suffix="/${parent##*/}$suffix"; parent="${parent%/*}"
    [[ -n "$parent" ]] || parent=/
  done
  resolved="$(cd "$parent" && pwd -P)$suffix/$leaf"
  while [[ "$resolved" == *'//'* ]]; do resolved="${resolved//\/\//\/}"; done
  project="$(cd "$project" && pwd -P)"
  local user_home
  user_home="$(cd "$HOME" && pwd -P)"
  case "$resolved" in /|"$user_home"|"$project"|/Applications)
    echo 'ERROR: refusing protected app path' >&2; return 1 ;;
  esac
  case "$project/" in "$resolved/"*) echo 'ERROR: output contains the project' >&2; return 1 ;; esac
  case "$user_home/" in "$resolved/"*) echo 'ERROR: output contains the home directory' >&2; return 1 ;; esac
  if [[ "$mode" == build ]]; then
    case "$resolved" in /Applications/*|/System/*|/Library/*|/usr/*|/bin/*|/sbin/*)
      echo 'ERROR: build output must not be a system installation path' >&2; return 1 ;;
    esac
    case "$resolved/" in "$project/.build/staging/"*|"$project/.build/.bundle-swap."*)
      echo 'ERROR: output overlaps build staging' >&2; return 1 ;;
    esac
  fi
  printf '%s\n' "$resolved"
}

verify_app_bundle() {
  local app="$1" identifier
  [[ -x "$app/Contents/MacOS/AgentMonitorBar" \
     && -f "$app/Contents/Resources/AppIcon.icns" \
     && -f "$app/Contents/Resources/backend/agent_monitor/__main__.py" \
     && -f "$app/Contents/Resources/backend/agent_monitor/web/index.html" ]] || return 1
  /usr/bin/plutil -lint "$app/Contents/Info.plist" >/dev/null || return 1
  identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" || return 1
  [[ "$identifier" == "$BUNDLE_ID" ]] || return 1
  codesign --verify --deep --strict "$app" || return 1
}

publish_app_bundle() (
  set -euo pipefail
  local source="$1" destination="$2" check="$3" parent transaction
  local new_move_started=0 committed=0
  parent="${destination%/*}"
  mkdir -p "$parent" || exit 1
  transaction="$(mktemp -d "$parent/.bundle-swap.XXXXXX")" || exit 1
  cleanup_bundle_swap() {
    local status=$?
    trap - EXIT INT TERM
    if [[ "$committed" -eq 0 ]]; then
      if [[ "$new_move_started" -eq 1 && ! -e "$transaction/new.app" ]]; then
        if ! rm -rf -- "$destination"; then
          echo "ERROR: cannot remove failed bundle; backup retained at $transaction" >&2
          exit 1
        fi
      fi
      if [[ -e "$transaction/previous.app" || -L "$transaction/previous.app" ]]; then
        if [[ -e "$destination" || -L "$destination" ]] || ! mv -- "$transaction/previous.app" "$destination"; then
          echo "ERROR: rollback failed; old bundle retained at $transaction/previous.app" >&2
          exit 1
        fi
      fi
    fi
    rm -rf -- "$transaction"
    exit "$status"
  }
  trap cleanup_bundle_swap EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  /usr/bin/ditto "$source" "$transaction/new.app" || exit 1
  "$check" "$transaction/new.app" || exit 1
  if [[ -e "$destination" || -L "$destination" ]]; then
    mv -- "$destination" "$transaction/previous.app" || exit 1
  fi
  new_move_started=1
  mv -- "$transaction/new.app" "$destination" || exit 1
  "$check" "$destination" || exit 1
  committed=1
)
