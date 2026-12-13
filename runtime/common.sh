#!/bin/bash
set -euo pipefail

runtime_scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repo="$(cd "$runtime_scripts/.." && pwd -P)"
build="$repo/.build"
cache="$build/cache"
work="$build/work"
deps="$build/deps"
lock="$runtime_scripts/sources.lock"
jobs="${OW_JOBS:-$(/usr/sbin/sysctl -n hw.logicalcpu)}"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin
export LC_ALL=C
export HOME="$build/home" TMPDIR="$build/tmp"
export XDG_CACHE_HOME="$build/home/cache" XDG_CONFIG_HOME="$build/home/config"
export MACOSX_DEPLOYMENT_TARGET=14.0
# Compiler flag that records __FILE__ relative to .build, for builds whose output ships.
prefix_map="-fmacro-prefix-map=$build/="
mkdir -p "$cache" "$work" "$build/logs" "$HOME" "$TMPDIR"

die() {
    echo "$*" >&2
    exit 1
}

archive_for() {
    awk -F '|' -v component="$1" '$1 == component { print $3; found = 1 } END { if (!found) exit 1 }' "$lock"
}

extract() {
    local archive="$1" directory="$2" marker
    marker="$work/.unpacked-${archive}"
    if [[ ! -f "$marker" || ! -d "$work/$directory" ]]; then
        rm -rf "$work/$directory"
        tar xf "$cache/$archive" -C "$work"
        [[ -d "$work/$directory" ]]
        touch "$marker"
    fi
}

prepare_inputs() {
    "$runtime_scripts/fetch.sh"
    extract "$(archive_for wine)" sources
    extract "$(archive_for llvm-mingw)" llvm-mingw-20261202-ucrt-macos-universal
    extract "$(archive_for moltenvk)" MoltenVK
}

mingw="$work/llvm-mingw-20261202-ucrt-macos-universal/bin"
moltenvk="$work/MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"
