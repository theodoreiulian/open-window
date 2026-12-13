#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  scripts/footprint-check.sh [--ow <path>] [--skip-build]
  scripts/footprint-check.sh [--live-home] [--] <custom command...>

Verifies the ARCHITECTURE.md section 3 filesystem clutter budget in an isolated
temporary HOME (or real $HOME with --live-home) using a snapshot timestamp
marker and `find "$CHECK_HOME" -newer "$MARKER"`.
In default mode, builds a temporary mock x86_64 Wine runtime, exercises `ow`
commands, validates touched paths, runs `ow uninstall --all --yes`, and verifies
that all three OpenWindow directories are completely removed.
In --live-home mode, runs the custom command against real $HOME, reports every
touched path outside §3, and separately reports the macOS-managed Metal caches under
$(getconf DARWIN_USER_CACHE_DIR): d3dm, dxmt and dev.openwindow.OpenWindow.wineloader.
EOF
}

resolve_repo_root() {
  local source="${BASH_SOURCE[0]}"
  local dir=""
  while [[ -L "$source" ]]; do
    dir="$(cd -- "$(dirname -- "$source")" && pwd -P)"
    source="$(readlink "$source")"
    if [[ "$source" != /* ]]; then
      source="$dir/$source"
    fi
  done
  dir="$(cd -- "$(dirname -- "$source")" && pwd -P)"
  cd -- "$dir/.." && pwd -P
}

resolve_existing_path() {
  local raw="$1"
  local dir=""
  dir="$(cd -- "$(dirname -- "$raw")" && pwd -P)"
  printf '%s/%s\n' "$dir" "$(basename -- "$raw")"
}

WORK_TMP=""
cleanup() {
  if [[ -n "$WORK_TMP" && -d "$WORK_TMP" ]]; then
    rm -rf "$WORK_TMP"
  fi
}
trap cleanup EXIT

OW_BIN="${OW_BIN:-}"
SKIP_BUILD=0
LIVE_HOME=0
HAS_CUSTOM_CMD=0
CUSTOM_CMD=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ow)
      if [[ $# -lt 2 ]]; then
        echo "[footprint-check] Error: --ow requires a path argument" >&2
        exit 2
      fi
      OW_BIN="$2"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    --live-home)
      LIVE_HOME=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      if [[ $# -eq 0 ]]; then
        echo "[footprint-check] Error: '--' requires a custom command" >&2
        usage >&2
        exit 2
      fi
      HAS_CUSTOM_CMD=1
      CUSTOM_CMD=("$@")
      break
      ;;
    -*)
      echo "[footprint-check] Error: unknown option '$1'" >&2
      usage >&2
      exit 2
      ;;
    *)
      HAS_CUSTOM_CMD=1
      CUSTOM_CMD=("$@")
      break
      ;;
  esac
done

REPO_ROOT="$(resolve_repo_root)"

if [[ -n "$OW_BIN" ]]; then
  if [[ ! -x "$OW_BIN" ]]; then
    echo "[footprint-check] Error: specified ow binary '$OW_BIN' is not executable" >&2
    exit 1
  fi
  OW_BIN="$(resolve_existing_path "$OW_BIN")"
fi

WORK_TMP="$(mktemp -d)"
WORK_TMP="$(cd -- "$WORK_TMP" && pwd -P)"
MARKER="$WORK_TMP/marker"

if [[ "$LIVE_HOME" -eq 1 ]]; then
  if [[ "$HAS_CUSTOM_CMD" -eq 0 ]]; then
    echo "[footprint-check] Error: --live-home requires a custom command after '--'" >&2
    usage >&2
    exit 2
  fi
  if [[ -z "${HOME:-}" || ! -d "$HOME" ]]; then
    echo "[footprint-check] Error: --live-home requires an existing HOME directory" >&2
    exit 1
  fi
  CHECK_HOME="$(cd -- "$HOME" && pwd -P)"
else
  CHECK_HOME="$WORK_TMP/home"
  # Standard folders every macOS home has; Foundation only writes caches into existing ones.
  mkdir -p "$CHECK_HOME/Library/Application Support" "$CHECK_HOME/Library/Caches" \
    "$CHECK_HOME/Library/HTTPStorages" "$CHECK_HOME/Library/Logs" "$CHECK_HOME/Library/Preferences"
fi

is_allowed_footprint_path() {
  local path="$1"
  local lib_dir="$CHECK_HOME/Library"
  local app_support_dir="$lib_dir/Application Support"
  local caches_dir="$lib_dir/Caches"
  local logs_dir="$lib_dir/Logs"

  case "$path" in
    "$lib_dir"|"$app_support_dir"|"$caches_dir"|"$logs_dir")
      [[ -d "$path" && ! -L "$path" ]]
      return $?
      ;;
    "$app_support_dir/OpenWindow"|"$app_support_dir/OpenWindow"/*)
      return 0
      ;;
    "$caches_dir/OpenWindow"|"$caches_dir/OpenWindow"/*)
      return 0
      ;;
    "$logs_dir/OpenWindow"|"$logs_dir/OpenWindow"/*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

assert_footprint_clean() {
  local phase="$1"
  local touched_count=0
  local violations=()
  local path=""

  if [[ "$LIVE_HOME" -eq 1 ]]; then
    while IFS= read -r -d '' path; do
      touched_count=$((touched_count + 1))
      if ! is_allowed_footprint_path "$path"; then
        violations+=("$path")
      fi
    done < <(find "$CHECK_HOME" -mindepth 1 -newer "$MARKER" \( -type f -o -type d -o -type l \) -print0 2>/dev/null)
  else
    while IFS= read -r -d '' path; do
      touched_count=$((touched_count + 1))
      if ! is_allowed_footprint_path "$path"; then
        violations+=("$path")
      fi
    done < <(find "$CHECK_HOME" -mindepth 1 -newer "$MARKER" \( -type f -o -type d -o -type l \) -print0)
  fi

  if [[ ${#violations[@]} -gt 0 ]]; then
    echo "[footprint-check] FAIL ($phase): found path(s) outside ARCHITECTURE.md §3 clutter budget:" >&2
    for path in "${violations[@]}"; do
      echo "  - $path" >&2
    done
    return 1
  fi

  echo "[footprint-check] OK ($phase): verified $touched_count touched path(s) strictly within §3 budget"
}

# Foundation's URLSession.shared keeps a response cache in ~/Library/Caches/<bundle id or process name>
# and cookie/HSTS state in ~/Library/HTTPStorages/<...>. CFNetwork follows CFFIXED_USER_HOME, but it only
# writes when those parent folders already exist. Every real home has them, so the isolated HOME gets them
# too (see below); otherwise such a leak would be invisible here.
FOUNDATION_STORE_NAMES=(ow OpenWindowApp dev.openwindow.OpenWindow)

assert_no_foundation_network_stores() {
  local phase="$1"
  local name="" store="" violations=() stale=()
  for name in "${FOUNDATION_STORE_NAMES[@]}"; do
    for store in "$CHECK_HOME/Library/Caches/$name" "$CHECK_HOME/Library/HTTPStorages/$name"; do
      [[ -e "$store" || -L "$store" ]] || continue
      if [[ -n "$(find "$store" -newer "$MARKER" -print -quit 2>/dev/null)" ]]; then
        violations+=("$store")
      else
        stale+=("$store")
      fi
    done
  done
  local path=""
  for path in "${stale[@]+"${stale[@]}"}"; do
    echo "[footprint-check] Warning ($phase): stale Foundation network store from an older build: '$path' (safe to delete)" >&2
  done
  if [[ ${#violations[@]} -gt 0 ]]; then
    echo "[footprint-check] FAIL ($phase): Foundation URL cache/HTTP storage written outside §3 (use OpenWindowNetwork.session):" >&2
    for path in "${violations[@]}"; do
      echo "  - $path" >&2
    done
    return 1
  fi
  echo "[footprint-check] OK ($phase): no Foundation URL cache or HTTPStorages for ${FOUNDATION_STORE_NAMES[*]}"
}

# ARCHITECTURE.md section 3 exception: Metal caches macOS keeps under DARWIN_USER_CACHE_DIR.
# Reported, not failed. d3dm/<exe> and dxmt/<exe> can be shared with CrossOver.
check_darwin_metal_caches() {
  local darwin_cache_dir=""
  darwin_cache_dir="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)"
  if [[ -z "$darwin_cache_dir" ]]; then
    echo "[footprint-check] Darwin Metal caches: DARWIN_USER_CACHE_DIR unavailable"
    return 0
  fi

  local name="" dir="" path="" touched=()
  for name in d3dm dxmt dev.openwindow.OpenWindow.wineloader; do
    dir="${darwin_cache_dir%/}/$name"
    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
      echo "[footprint-check] Darwin Metal cache $name: absent"
      continue
    fi
    touched=()
    while IFS= read -r -d '' path; do
      touched+=("$path")
    done < <(find "$dir" -newer "$MARKER" -type f -print0 2>/dev/null)
    echo "[footprint-check] Darwin Metal cache $name: present (${#touched[@]} file(s) newer than marker)"
    for path in ${touched[@]+"${touched[@]}"}; do
      echo "  - ${path#"${darwin_cache_dir%/}/"}"
    done
  done
}

locate_ow_binary() {
  if [[ -n "$OW_BIN" ]]; then
    return 0
  fi

  if [[ "$SKIP_BUILD" -eq 0 ]]; then
    if [[ ! -f "$REPO_ROOT/Package.swift" ]]; then
      echo "[footprint-check] Error: Package.swift not found at '$REPO_ROOT'" >&2
      return 1
    fi
    echo "[footprint-check] Building 'ow' via swift build..."
    swift build --package-path "$REPO_ROOT" --product ow
    local debug_bin_dir
    debug_bin_dir="$(swift build --package-path "$REPO_ROOT" --show-bin-path | tail -n 1)"
    OW_BIN="$debug_bin_dir/ow"
  else
    local candidate_dirs=()
    if [[ -f "$REPO_ROOT/Package.swift" ]]; then
      local dbg_dir=""
      local rel_dir=""
      dbg_dir="$(swift build --package-path "$REPO_ROOT" --show-bin-path 2>/dev/null | tail -n 1 || true)"
      rel_dir="$(swift build --package-path "$REPO_ROOT" -c release --show-bin-path 2>/dev/null | tail -n 1 || true)"
      [[ -n "$dbg_dir" ]] && candidate_dirs+=("$dbg_dir")
      [[ -n "$rel_dir" ]] && candidate_dirs+=("$rel_dir")
    fi
    candidate_dirs+=("$REPO_ROOT/.build/app/Open Window.app/Contents/MacOS")

    local dir=""
    for dir in ${candidate_dirs[@]+"${candidate_dirs[@]}"}; do
      if [[ -x "$dir/ow" ]]; then
        OW_BIN="$dir/ow"
        break
      fi
    done
  fi

  if [[ -z "$OW_BIN" || ! -x "$OW_BIN" ]]; then
    echo "[footprint-check] Error: could not locate executable 'ow' binary (pass --ow <path> or build first)" >&2
    return 1
  fi
}

create_mock_runtime() {
  local runtime_dir="$1"
  mkdir -p \
    "$runtime_dir/bin" \
    "$runtime_dir/lib/wine/x86_64-unix" \
    "$runtime_dir/lib/wine/x86_64-windows" \
    "$runtime_dir/lib/wine/i386-windows" \
    "$runtime_dir/lib/graphics/dxmt/x86_64-windows" \
    "$runtime_dir/lib/graphics/dxmt/i386-windows" \
    "$runtime_dir/lib/graphics/dxmt/x86_64-unix" \
    "$runtime_dir/lib/graphics/dxvk/x86_64-windows" \
    "$runtime_dir/lib/graphics/dxvk/i386-windows" \
    "$runtime_dir/share/wine"

  cat > "$runtime_dir/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "version": "0.1.0-mock",
  "builtAt": "2026-01-01T00:00:00Z",
  "arch": "x86_64",
  "components": [
    {
      "name": "wine",
      "version": "0.1.0-mock",
      "license": "LGPL-2.1"
    }
  ]
}
JSON

  local compiled=0
  if command -v clang >/dev/null 2>&1; then
    local wine_src="$WORK_TMP/mock_wine.c"
    cat > "$wine_src" <<'EOF'
extern int puts(const char *s);
int main(void) {
    puts("mock-wine: ok");
    return 0;
}
EOF
    if clang -arch x86_64 -Wall -Wextra -Werror "$wine_src" -o "$runtime_dir/bin/wine" 2>/dev/null; then
      cp -f "$runtime_dir/bin/wine" "$runtime_dir/bin/wineserver"
      compiled=1
    fi
  fi

  if [[ "$compiled" -eq 0 ]]; then
    echo "[footprint-check] Note: clang -arch x86_64 unavailable; falling back to /usr/bin/true for mock x86_64 Mach-O runtime"
    cp -f /usr/bin/true "$runtime_dir/bin/wine"
    cp -f /usr/bin/true "$runtime_dir/bin/wineserver"
  fi

  chmod 755 "$runtime_dir/bin/wine" "$runtime_dir/bin/wineserver"
  if [[ "$compiled" -eq 1 ]] && command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - --timestamp=none "$runtime_dir/bin/wine" >/dev/null 2>&1 || true
    codesign --force --sign - --timestamp=none "$runtime_dir/bin/wineserver" >/dev/null 2>&1 || true
  fi
}

if [[ "$HAS_CUSTOM_CMD" -eq 1 ]]; then
  if [[ "$LIVE_HOME" -eq 1 ]]; then
    echo "[footprint-check] Live HOME: $CHECK_HOME"
  else
    echo "[footprint-check] Isolated HOME: $CHECK_HOME"
  fi
  touch "$MARKER"
  sleep 1
  echo "[footprint-check] Running custom command..."
  # Check the footprint even when the command fails, and report its status.
  cmd_rc=0
  env HOME="$CHECK_HOME" CFFIXED_USER_HOME="$CHECK_HOME" "${CUSTOM_CMD[@]}" || cmd_rc=$?
  rc=0
  if [[ "$cmd_rc" -ne 0 ]]; then
    echo "[footprint-check] Custom command exited with status $cmd_rc" >&2
    rc=1
  fi
  if ! assert_footprint_clean "custom command"; then
    rc=1
  fi
  if ! assert_no_foundation_network_stores "custom command"; then
    rc=1
  fi
  if [[ "$LIVE_HOME" -eq 1 ]]; then
    check_darwin_metal_caches
  fi
  exit "$rc"
fi

locate_ow_binary
MOCK_RUNTIME="$WORK_TMP/mock-runtime"
create_mock_runtime "$MOCK_RUNTIME"

echo "[footprint-check] Using ow: $OW_BIN"
echo "[footprint-check] Using mock runtime: $MOCK_RUNTIME"
echo "[footprint-check] Isolated HOME: $CHECK_HOME"

touch "$MARKER"
sleep 1

run_ow() {
  echo "[footprint-check] Running: ow $*"
  env HOME="$CHECK_HOME" CFFIXED_USER_HOME="$CHECK_HOME" OW_RUNTIME="$MOCK_RUNTIME" "$OW_BIN" "$@"
}

run_ow runtime info --json
run_ow bottle create test-footprint
run_ow bottle list --json
run_ow bottle set test-footprint msync false
run_ow footprint --json

if env HOME="$CHECK_HOME" CFFIXED_USER_HOME="$CHECK_HOME" OW_RUNTIME="$MOCK_RUNTIME" "$OW_BIN" logs --help >/dev/null 2>&1; then
  log_dir="$CHECK_HOME/Library/Logs/OpenWindow/test-footprint"
  if [[ -d "$log_dir" && -n "$(find "$log_dir" -type f -name '*.log*' -print -quit)" ]]; then
    run_ow logs test-footprint
  else
    echo "[footprint-check] Note: no log file present yet; checking 'ow logs test-footprint' non-fatally"
    env HOME="$CHECK_HOME" CFFIXED_USER_HOME="$CHECK_HOME" OW_RUNTIME="$MOCK_RUNTIME" "$OW_BIN" logs test-footprint || true
  fi
else
  echo "[footprint-check] Note: 'ow logs' subcommand not present; skipping"
fi

BOTTLE_CONFIG="$CHECK_HOME/Library/Application Support/OpenWindow/Bottles/test-footprint/bottle.json"
if [[ ! -f "$BOTTLE_CONFIG" ]]; then
  echo "[footprint-check] Error: expected bottle config was not created at '$BOTTLE_CONFIG'" >&2
  exit 1
fi

assert_footprint_clean "after bottle workflow"
assert_no_foundation_network_stores "after bottle workflow"

run_ow uninstall --all --yes

OPENWINDOW_ROOTS=(
  "$CHECK_HOME/Library/Application Support/OpenWindow"
  "$CHECK_HOME/Library/Caches/OpenWindow"
  "$CHECK_HOME/Library/Logs/OpenWindow"
)

for root_path in "${OPENWINDOW_ROOTS[@]}"; do
  if [[ -e "$root_path" || -L "$root_path" ]]; then
    echo "[footprint-check] FAIL (uninstall): OpenWindow directory still exists: '$root_path'" >&2
    exit 1
  fi
done
echo "[footprint-check] OK (uninstall): all three OpenWindow §3 directories completely removed"

assert_footprint_clean "after uninstall --all --yes"
assert_no_foundation_network_stores "after uninstall --all --yes"
echo "[footprint-check] PASS"
