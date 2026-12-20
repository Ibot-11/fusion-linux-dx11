#!/usr/bin/env bash
set -euo pipefail
unset QT_QPA_PLATFORM QT_PLUGIN_PATH QT_QPA_PLATFORM_PLUGIN_PATH

APP_DIR="${FUSION_APP_DIR:-$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")}"
PREFIX_DIR="${FUSION_PREFIX_DIR:-compatdata-exp-dx11}"
if [[ -f "$APP_DIR/prefix-dir" ]]; then PREFIX_DIR="$(cat "$APP_DIR/prefix-dir")"; fi
STEAM_DIR="$(python3 "$APP_DIR/proton.py" steam || true)"
PROTON_DIR="$(python3 "$APP_DIR/fusion_runtime.py" resolve "$APP_DIR")"

export STEAM_COMPAT_DATA_PATH="$APP_DIR/$PREFIX_DIR"
if [[ -n "$STEAM_DIR" ]]; then
  export STEAM_COMPAT_CLIENT_INSTALL_PATH="$STEAM_DIR"
fi
if [[ -f "$APP_DIR/spacemouse-enabled" ]]; then
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:+$WINEDLLOVERRIDES;}siappdll=n,b"
fi

# Remove an inherited legacy Fusion layer while preserving unrelated layers.
if [[ -n "${VK_INSTANCE_LAYERS:-}" ]]; then
  IFS=: read -ra fusion_layers <<< "$VK_INSTANCE_LAYERS"
  fusion_kept_layers=()
  for fusion_layer in "${fusion_layers[@]}"; do
    [[ "$fusion_layer" == VK_LAYER_FUSION_present_sync ]] || fusion_kept_layers+=("$fusion_layer")
  done
  export VK_INSTANCE_LAYERS="$(IFS=:; echo "${fusion_kept_layers[*]}")"
fi

# DXVK Configuration
[[ ! -f "$APP_DIR/dxvk.conf" ]] || export DXVK_CONFIG_FILE="$APP_DIR/dxvk.conf"
export DXVK_LOG_PATH="$APP_DIR/logs"
export DXVK_LOG_LEVEL=info

# Load custom GPU overrides if present (e.g. DRI_PRIME, VK_DRIVER_FILES)
if [[ -f "$APP_DIR/gpu.conf" ]]; then
  # shellcheck source=/dev/null
  source "$APP_DIR/gpu.conf"
fi

export BROWSER="$APP_DIR/browser-request.py"
export WINEDEBUG="${WINEDEBUG--all}"

mkdir -p "$STEAM_COMPAT_DATA_PATH" "$DXVK_LOG_PATH"

# A wineserver from another runtime can outlive Fusion in this prefix (Autodesk's
# ADPClientService.exe keeps it running). Fusion would then attach to it and miss
# the server-side fixes of the pinned runtime, so stop it while Fusion is closed.
fusion_running() {
  # Match argv[0] only: this script's own arguments name Fusion360.exe as well.
  local cmdline argv0
  for cmdline in /proc/[0-9]*/cmdline; do
    IFS= read -r -d '' argv0 < "$cmdline" 2>/dev/null || continue
    [[ "$argv0" == *[\\/]Fusion360.exe ]] && return 0
  done
  return 1
}
stop_foreign_wineserver() {
  local prefix="$STEAM_COMPAT_DATA_PATH/pfx" expected dev ino server_dir pid exe
  [[ -d "$prefix" ]] || return 0
  expected="$(readlink -f -- "$PROTON_DIR/files/bin/wineserver")" || return 0
  read -r dev ino < <(stat -L -c '%d %i' -- "$prefix") || return 0
  server_dir="$(printf 'server-%x-%x' "$dev" "$ino")"
  for pid in $(pgrep -u "$(id -u)" -x wineserver || true); do
    [[ "$(readlink "/proc/$pid/cwd" 2>/dev/null)" == */"$server_dir" ]] || continue
    exe="$(readlink -f "/proc/$pid/exe" 2>/dev/null)" || continue
    [[ "$exe" != "$expected" ]] || return 0
    if fusion_running; then
      echo "Warning: Fusion is running on another runtime's wineserver ($exe); close Fusion to switch to $PROTON_DIR." >&2
      return 0
    fi
    echo "Stopping wineserver of a previous runtime: $exe" >&2
    WINEPREFIX="$prefix" "$exe" -k 2>/dev/null || true
    for _ in $(seq 50); do
      kill -0 "$pid" 2>/dev/null || return 0
      sleep 0.2
    done
    echo "Warning: the previous wineserver ($pid) did not exit." >&2
    return 0
  done
}
stop_foreign_wineserver

if [[ "${1:-}" == --set-dpi ]]; then
  DPI="${2:-}"
  case "$DPI" in 96|120|144|168|192) ;; *)
    echo "Error: unsupported Fusion DPI value '$DPI'." >&2
    exit 2
  esac
  export WINEPREFIX="$STEAM_COMPAT_DATA_PATH/pfx"
  if [[ -L "$WINEPREFIX/drive_c/windows/system32/kernel32.dll" && ! -e "$WINEPREFIX/drive_c/windows/system32/kernel32.dll" ]]; then
    "$PROTON_DIR/proton" run cmd /c exit 0 >/dev/null 2>&1 || true
  fi
  export LD_LIBRARY_PATH="$PROTON_DIR/files/lib/x86_64-linux-gnu:$PROTON_DIR/files/lib/i386-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  export WINEDLLPATH="$PROTON_DIR/files/lib/vkd3d:$PROTON_DIR/files/lib/wine${WINEDLLPATH:+:$WINEDLLPATH}"
  export WINENTSYNC=1 WINEESYNC=1 WINEFSYNC=1
  WINE="$PROTON_DIR/files/bin/wine"
  "$WINE" reg add "HKEY_CURRENT_USER\\Control Panel\\Desktop" /v LogPixels /t REG_DWORD /d "$DPI" /f >/dev/null
  "$WINE" reg add "HKEY_CURRENT_USER\\Software\\Wine\\Fonts" /v LogPixels /t REG_DWORD /d "$DPI" /f >/dev/null
  echo "Fusion UI scale set to $DPI DPI."
  exit 0
fi

exec "$PROTON_DIR/proton" run "$@"
