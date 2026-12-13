#!/bin/bash
set -euo pipefail

import_home="${HOME:?HOME is required}"
source "$(dirname "$0")/common.sh"
runtime="${OW_RUNTIME:-$build/dist/runtime}"
runtime="$(cd "$runtime" && pwd -P)"
[[ -x "$runtime/bin/wine" && -x "$runtime/bin/wineserver" && -f "$runtime/manifest.json" ]] ||
    die "Run runtime/assemble.sh before the smoke test."
prepare_inputs
mkdir -p "$build/test-prefixes"
run="$(mktemp -d "$build/test-prefixes/smoke.XXXXXXXX")"
results="$run/results"
mkdir -p "$results" "$run/home" "$run/tmp" "$run/cache"
prefix="$run/prefix"
console="$prefix/drive_c/ow-smoke"
wine="$runtime/bin/wine"
server="$runtime/bin/wineserver"
timed="$runtime_scripts/tests/run-timed.py"
timeout="${OW_SMOKE_TIMEOUT:-120}"
base=(/usr/bin/env -i "PATH=$runtime/bin:/usr/bin:/bin" "LANG=en_US.UTF-8"
      "HOME=$run/home" "TMPDIR=$run/tmp" "USER=ow-smoke" "LOGNAME=ow-smoke"
      "XDG_CACHE_HOME=$run/cache" "MTL_SHADER_CACHE_PATH=$run/cache"
      "DXMT_SHADER_CACHE_PATH=$run/cache/dxmt"
      "WINEPREFIX=$prefix" "WINELOADER=$wine" "WINESERVER=$server"
      "WINEDEBUG=-all" "OW_GRAPHICS_BACKEND=wined3d" "WINEMSYNC=1" "ROSETTA_ADVERTISE_AVX=1" "DOTNET_EnableWriteXorExecute=0"
      "WINEDLLPATH=$runtime/lib/wine" "DXVK_LOG_PATH=none" "DXVK_SHADER_CACHE=0"
      "DXVK_STATE_CACHE=0")

cleanup() {
    "${base[@]}" "$server" -k >/dev/null 2>&1 || true
    /usr/bin/python3 "$timed" 15 "${base[@]}" "$server" -w >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
cd "$run"
printf 'Smoke results in %s\n' "$results"

failed=0
check() {
    local kind="$1" name="$2" log status elapsed
    shift 2
    log="$results/$name.log"
    if /usr/bin/python3 "$timed" "$timeout" "$@" > "$log" 2>&1; then
        status=PASS
    else
        status=FAIL
        [[ "$kind" != required ]] || failed=1
    fi
    elapsed="$(tail -n1 "$log")"
    printf '%-4s  %-23s %s\n' "$status" "$name" "$elapsed" | tee -a "$results/summary.txt"
    if [[ "$status" == FAIL ]]; then
        tail -n 16 "$log" >&2
        return 1
    fi
}

normal='winemenubuilder.exe,mscoree,mshtml=d'
check required links /usr/bin/python3 "$runtime_scripts/relocate-macho.py" "$runtime" || true
check required version "${base[@]}" "WINEDLLOVERRIDES=$normal" "$wine" --version || true
check required wineboot "${base[@]}" "WINEDLLOVERRIDES=$normal" "$wine" wineboot -i ||
    die "Prefix initialization failed. See $results."
[[ ! -e "$prefix/dosdevices/z:" && ! -L "$prefix/dosdevices/z:" ]] ||
    die "Wine created a Z: drive in $prefix."
profiles=0
for profile in "$prefix/drive_c/users/"*; do
    [[ -d "$profile" && "${profile##*/}" != Public ]] || continue
    profiles=$((profiles + 1))
    for folder in Desktop Documents Downloads Music Pictures Videos; do
        [[ -d "$profile/$folder" && ! -L "$profile/$folder" ]] ||
            die "Windows profile folder is missing or linked to the host: $profile/$folder"
    done
    [[ ! -L "$profile/Desktop/My Mac Desktop" ]] || die "Windows desktop exposes the Mac desktop."
done
[[ "$profiles" -gt 0 ]] || die "Wine did not create a private Windows user profile."
check required cmd-ver "${base[@]}" "WINEDLLOVERRIDES=$normal" "$wine" cmd /c ver || true
mkdir -p "$console"
for arch in x86_64 i686; do
    compiler="$mingw/$arch-w64-mingw32-clang"
    "$compiler" -Wall -Wextra -Werror "$runtime_scripts/tests/console.c" -o "$console/console-$arch.exe"
    "$compiler" -Wall -Wextra -Werror "$runtime_scripts/tests/d3d.c" -o "$console/d3d-$arch.exe" \
        -ldxguid -luuid
    check required "console-$arch" "${base[@]}" "WINEDLLOVERRIDES=$normal" \
        "$wine" "C:\ow-smoke\console-$arch.exe" || true
    # BOOLEAN syscall arguments with stale upper bytes (wine-syscall-narrow-args.patch).
    "$compiler" -Wall -Wextra -Werror "$runtime_scripts/tests/syscall-args.c" -o "$console/syscall-args-$arch.exe"
    check required "syscall-narrow-args-$arch" "${base[@]}" "WINEDLLOVERRIDES=$normal" \
        "$wine" "C:\ow-smoke\syscall-args-$arch.exe" || true
    # Without OW_WINDOWS_USER the Windows user stays "crossover", as in existing bottles.
    "$compiler" -Wall -Wextra -Werror "$runtime_scripts/tests/username.c" -o "$console/username-$arch.exe" -lshell32
    check required "user-name-default-$arch" "${base[@]}" "WINEDLLOVERRIDES=$normal" "SMOKE_EXPECT_USER=crossover" \
        "$wine" "C:\ow-smoke\username-$arch.exe" || true
done

"$mingw/x86_64-w64-mingw32-clang" -Wall -Wextra -Werror \
    -I"$work/MoltenVK/MoltenVK/include" "$runtime_scripts/tests/vulkan.c" -o "$console/vulkan.exe"
check required vulkan "${base[@]}" "WINEDLLOVERRIDES=$normal" \
    "$wine" 'C:\ow-smoke\vulkan.exe' || true

pe_identity() {
    /usr/bin/python3 - "$1" <<'PYTHON'
from pathlib import Path
import struct
import sys

data = Path(sys.argv[1]).read_bytes()
offset, = struct.unpack_from("<I", data, 0x3c)
print(*(hex(struct.unpack_from("<I", data, offset + delta)[0]) for delta in (80, 8)))
PYTHON
}

probe() {
    local kind="$1" label="$2" backend="$3" directory="$4" api="$5" arch="$6"
    local gptk="${7:-}" binary="${8:-$wine}" machine=x86_64-windows dllpath identity size stamp
    [[ "$arch" != i686 ]] || machine=i386-windows
    dllpath="$(cd "${binary%/*}/../lib/wine" && pwd -P)"
    identity="$(pe_identity "$directory/$machine/$api.dll")" || die "Missing PE for $label"
    read -r size stamp <<< "$identity"
    check "$kind" "$label" "${base[@]}" "OW_GRAPHICS_BACKEND=$backend" "OW_D3DMETAL_ROOT=$gptk" \
        "WINEDEBUG=+owcompat,+loaddll" "WINEDLLOVERRIDES=$normal" "WINELOADER=$binary" \
        "WINEDLLPATH=$dllpath" "$binary" "C:\ow-smoke\d3d-$arch.exe" "$api" "$size" "$stamp"
}

graphics_hashes() {
    find "$prefix/drive_c/windows/system32" "$prefix/drive_c/windows/syswow64" \
        -type f \( -name 'd3d*.dll' -o -name dxgi.dll -o -name winemetal.dll \) \
        -exec shasum -a 256 {} + | sort
}

graphics_hashes > "$results/prefix-graphics.before"

for arch in x86_64 i686; do
    probe required "dxmt-$arch" dxmt "$runtime/lib/graphics/dxmt" d3d11 "$arch" || true
    probe required "dxvk-d3d11-$arch" dxvk "$runtime/lib/graphics/dxvk" d3d11 "$arch" || true
    probe required "wined3d-d3d9-$arch" wined3d "$runtime/lib/wine" d3d9 "$arch" || true
done
# The Steep profile clamps unsupported counts; an ordinary executable must not.
# Read pixels after a shader draw+resolve, beyond just successful device creation.
for arch in x86_64 i686; do
    mkdir -p "$console/msaa-$arch"
    "$mingw/$arch-w64-mingw32-clang" -Wall -Wextra -Werror \
        "$runtime_scripts/tests/msaa.c" -o "$console/msaa-$arch/probe.exe" -ldxguid -luuid -ld3dcompiler
    cp "$console/msaa-$arch/probe.exe" "$console/msaa-$arch/steep.exe"
    for mode in generic steep; do
        exe=probe enabled=0
        [[ "$mode" != steep ]] || { exe=steep; enabled=1; }
        check required "dxmt-msaa-$mode-$arch" "${base[@]}" "OW_GRAPHICS_BACKEND=dxmt" \
            "WINEDLLOVERRIDES=$normal" "DXMT_LOG_PATH=none" "MTL_DEBUG_LAYER=1" \
            "$wine" "C:\\ow-smoke\\msaa-$arch\\$exe.exe" "$enabled" || true
    done
done
probe required dxvk-d3d9-wined3d dxvk "$runtime/lib/wine" d3d9 i686 || true

import="${OW_D3DMETAL_PATH:-}"
if [[ -z "$import" && -n "${OW_D3DMETAL_VERSION:-}" ]]; then
    import="$import_home/Library/Application Support/OpenWindow/Components/d3dmetal/$OW_D3DMETAL_VERSION"
fi
if [[ -n "$import" ]]; then
    [[ -f "$import/external/libd3dshared.dylib" ]] || die "D3DMetal import not found: $import"
    probe required d3dmetal-x86_64 d3dmetal "$import/wine" d3d11 x86_64 "$import" || true
    probe required d3dmetal-i386-fallback d3dmetal "$runtime/lib/graphics/dxmt" d3d11 i686 "$import" || true
    probe required auto-x86_64-d3dmetal auto "$import/wine" d3d11 x86_64 "$import" || true
    probe required auto-i686-dxmt auto "$runtime/lib/graphics/dxmt" d3d11 i686 "$import" || true
else
    echo 'SKIP  d3dmetal-x86_64 (no import selected)' | tee -a "$results/summary.txt"
fi

probe required auto-x86_64-no-d3dmetal auto "$runtime/lib/graphics/dxmt" d3d11 x86_64 "" || true
probe required missing-d3dmetal-fallback d3dmetal "$runtime/lib/graphics/dxmt" d3d11 x86_64 "$run/missing-d3dmetal" || true
no_dxmt="$run/no-dxmt-runtime"
cp -cRp "$runtime" "$no_dxmt"
rm -rf "$no_dxmt/lib/graphics/dxmt"
probe required missing-dxmt-fallback dxmt "$no_dxmt/lib/wine" d3d11 x86_64 "" "$no_dxmt/bin/wine" || true

"$mingw/x86_64-w64-mingw32-clang" -Wall -Wextra -Werror \
    "$runtime_scripts/tests/child.c" -o "$console/parent.exe"
cp "$console/d3d-x86_64.exe" "$console/selected-child.exe"
identity="$(pe_identity "$runtime/lib/graphics/dxmt/x86_64-windows/d3d11.dll")"
read -r size stamp <<< "$identity"
cat > "$run/compatdb.json" <<'JSON'
{"schemaVersion":1,"entries":[{"match":{"exeName":"SELECTED-CHILD.EXE"},"graphicsBackend":"dxmt","env":{"DXMT_LOG_LEVEL":"info"}}]}
JSON
check required child-backend "${base[@]}" "OW_COMPATDB=$run/compatdb.json" \
    "WINEDEBUG=+owcompat,+loaddll" "WINEDLLOVERRIDES=$normal" "$wine" \
    'C:\ow-smoke\parent.exe' "C:\ow-smoke\selected-child.exe d3d11 $size $stamp" || true
for entry in 'parent.exe arch=x86_64 backend=wined3d' 'selected-child.exe arch=x86_64 backend=dxmt'; do
    if ! grep -F "$entry" "$results/child-backend.log" >/dev/null; then
        echo "Missing backend trace for $entry" >&2
        failed=1
    fi
done

# appendArguments runs after Wine builds both the 64-bit and the WoW64 parameters.
# The original line already holds --ow-one, so it must not be repeated.
cat > "$run/append.json" <<'JSON'
{"schemaVersion":1,"entries":[
 {"match":{"exeName":"CMDLINE-X86_64.EXE"},"appendArguments":["--ow-one","--ow two"]},
 {"match":{"exeName":"cmdline-i686.exe"},"appendArguments":["--ow-one","--ow two"]}]}
JSON
for arch in x86_64 i686; do
    "$mingw/$arch-w64-mingw32-clang" -Wall -Wextra -Werror "$runtime_scripts/tests/cmdline.c" \
        -o "$console/cmdline-$arch.exe" -lshell32
    check required "append-arguments-$arch" "${base[@]}" "OW_COMPATDB=$run/append.json" \
        "WINEDEBUG=+owcompat" "WINEDLLOVERRIDES=$normal" "SMOKE_EXPECT_ARGV=first original|--ow-one|--ow two" \
        "$wine" "C:\ow-smoke\cmdline-$arch.exe" "first original" --ow-one || true
done

# Steam app ID rules. The parent sets SteamAppId=123 in its Windows environment
# only, as Steam does for a game, and the hook reads it in the child. Tiers:
# exe+app beats app, which beats exe; env and dllOverrides merge key by key.
# The child checks the merged env through GetEnvironmentVariableW, the way PE
# modules (DXMT, DXVK) read it: the rule's SMOKE_TIER replaces the Smoke_Tier
# it inherits in its Windows environment (names compare case-insensitively).
for arch in x86_64 i686; do
    "$mingw/$arch-w64-mingw32-clang" -Wall -Wextra -Werror "$runtime_scripts/tests/child.c" \
        -o "$console/appid-parent-$arch.exe"
    "$mingw/$arch-w64-mingw32-clang" -Wall -Wextra -Werror "$runtime_scripts/tests/envprobe.c" \
        -o "$console/appid-child-$arch.exe"
    cat > "$run/appid-$arch.json" <<JSON
{"schemaVersion":1,"entries":[
 {"id":"exe-and-app","match":{"exeName":"appid-child-$arch.exe","steamAppID":123},"env":{"SMOKE_TIER":"both"}},
 {"id":"app-only","match":{"steamAppID":123},"graphicsBackend":"dxmt","env":{"SMOKE_TIER":"app","SMOKE_APP":"1"}},
 {"id":"exe-only","match":{"exeName":"appid-child-$arch.exe"},"graphicsBackend":"wined3d",
  "env":{"SMOKE_TIER":"exe","SMOKE_EXE":"1"},"dllOverrides":{"smokeprobe":"n"}}]}
JSON
    machine=x86_64
    [[ "$arch" != i686 ]] || machine=i386
    check required "steam-appid-$arch" "${base[@]}" "OW_COMPATDB=$run/appid-$arch.json" \
        "WINEDEBUG=+owcompat" "WINEDLLOVERRIDES=$normal" "Smoke_Tier=inherited" \
        "SMOKE_EXPECT_ENV=SMOKE_TIER=both;SMOKE_APP=1;SMOKE_EXE=1" "$wine" \
        "C:\ow-smoke\appid-parent-$arch.exe" "C:\ow-smoke\appid-child-$arch.exe" SteamAppId=123 || true
    check required "steam-appid-none-$arch" "${base[@]}" "OW_COMPATDB=$run/appid-$arch.json" \
        "WINEDEBUG=+owcompat" "WINEDLLOVERRIDES=$normal" "Smoke_Tier=inherited" \
        "SMOKE_EXPECT_ENV=SMOKE_TIER=exe;SMOKE_EXE=1;!SMOKE_APP" "$wine" \
        "C:\ow-smoke\appid-parent-$arch.exe" "C:\ow-smoke\appid-child-$arch.exe" || true
    for entry in 'steam app id 123' "image=appid-child-$arch.exe arch=$machine backend=dxmt" \
                 'env SMOKE_TIER=both' 'env SMOKE_APP=1' 'env SMOKE_EXE=1' 'dll smokeprobe=n'; do
        if ! grep -F "$entry" "$results/steam-appid-$arch.log" >/dev/null; then
            echo "steam-appid-$arch: missing trace '$entry'" >&2
            failed=1
        fi
    done
    for entry in "image=appid-child-$arch.exe arch=$machine backend=wined3d" 'env SMOKE_TIER=exe'; do
        if ! grep -F "$entry" "$results/steam-appid-none-$arch.log" >/dev/null; then
            echo "steam-appid-none-$arch: missing trace '$entry'" >&2
            failed=1
        fi
    done
    if grep -F -e 'steam app id' -e 'SMOKE_APP' "$results/steam-appid-none-$arch.log" >/dev/null; then
        echo "steam-appid-none-$arch: a Steam app ID rule matched without SteamAppId" >&2
        failed=1
    fi
done

# OPENWINDOW_THREAD_QOS from a compat rule gives the process's threads a QoS class.
cat > "$run/qos.json" <<'JSON'
{"schemaVersion":1,"entries":[
 {"match":{"exeName":"console-x86_64.exe"},"env":{"OPENWINDOW_THREAD_QOS":"user-interactive"}},
 {"match":{"exeName":"console-i686.exe"},"env":{"OPENWINDOW_THREAD_QOS":"fastest"}}]}
JSON
check required thread-qos "${base[@]}" "OW_COMPATDB=$run/qos.json" "WINEDEBUG=+owcompat" \
    "WINEDLLOVERRIDES=$normal" "$wine" 'C:\ow-smoke\console-x86_64.exe' || true
check required thread-qos-invalid "${base[@]}" "OW_COMPATDB=$run/qos.json" "WINEDEBUG=+owcompat" \
    "WINEDLLOVERRIDES=$normal" "$wine" 'C:\ow-smoke\console-i686.exe' || true
if ! grep -F 'thread qos user-interactive' "$results/thread-qos.log" >/dev/null ||
   ! grep -F 'unknown OPENWINDOW_THREAD_QOS fastest' "$results/thread-qos-invalid.log" >/dev/null; then
    echo "thread-qos: missing trace" >&2
    failed=1
fi

# icu.dll (wine-icu.patch) loads only where the compat env sets OPENWINDOW_ICU=1, then
# answers the MSVC C++ library's std::chrono time zone queries from the host ICU.
cat > "$run/icu.json" <<'JSON'
{"schemaVersion":1,"entries":[
 {"match":{"exeName":"icu-x86_64.exe"},"env":{"OPENWINDOW_ICU":"1"}},
 {"match":{"exeName":"icu-i686.exe"},"env":{"OPENWINDOW_ICU":"1"}}]}
JSON
for arch in x86_64 i686; do
    "$mingw/$arch-w64-mingw32-clang" -Wall -Wextra -Werror "$runtime_scripts/tests/icu.c" \
        -o "$console/icu-$arch.exe"
    check required "icu-enabled-$arch" "${base[@]}" "OW_COMPATDB=$run/icu.json" "SMOKE_EXPECT_ICU=1" \
        "WINEDLLOVERRIDES=$normal" "$wine" "C:\ow-smoke\icu-$arch.exe" || true
    check required "icu-disabled-$arch" "${base[@]}" "SMOKE_EXPECT_ICU=0" \
        "WINEDLLOVERRIDES=$normal" "$wine" "C:\ow-smoke\icu-$arch.exe" || true
done

# assemble.sh ships PE modules without DWARF, which Wine's dbghelp would otherwise parse.
check required pe-no-dwarf /bin/bash -c '
    for module in "$1"/lib/wine/i386-windows/*.dll "$1"/lib/wine/x86_64-windows/*.dll; do
        if "$2" -h "$module" | grep -F .debug_ >/dev/null; then echo "DWARF in $module"; exit 1; fi
    done' pe-no-dwarf "$runtime" "$mingw/llvm-objdump" || true

printf '{"schemaVersion":1,"entries":[' > "$run/malformed.json"
check required malformed-compat "${base[@]}" "OW_COMPATDB=$run/malformed.json" \
    "WINEDEBUG=+owcompat" "WINEDLLOVERRIDES=$normal" "$wine" cmd /c ver || true
if ! grep -F 'cmd.exe arch=x86_64 backend=wined3d' "$results/malformed-compat.log" >/dev/null; then
    echo "Missing WineD3D fallback trace for malformed JSON" >&2
    failed=1
fi

graphics_hashes > "$results/prefix-graphics.after"
check required prefix-graphics cmp "$results/prefix-graphics.before" "$results/prefix-graphics.after" || true

# wineboot rebuilds the volatile USERPROFILE when a session starts, so start a new one.
cleanup
"${base[@]}" "OW_WINDOWS_USER=user" "WINEDLLOVERRIDES=$normal" "$wine" wineboot >/dev/null 2>&1 || true
for arch in x86_64 i686; do
    check required "user-name-env-$arch" "${base[@]}" "OW_WINDOWS_USER=user" "WINEDLLOVERRIDES=$normal" \
        "SMOKE_EXPECT_USER=user" "$wine" "C:\ow-smoke\username-$arch.exe" || true
done
exit "$failed"
