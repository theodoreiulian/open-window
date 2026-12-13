#!/bin/bash
set -euo pipefail

import_home="${HOME:?HOME is required}"
source "$(dirname "$0")/common.sh"
[[ $# == 2 ]] || die "Usage: $0 VERSION APPLE_GPTK_DMG_OR_FOLDER"
version="$1"
source_path="$(/usr/bin/python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve())' "$2")"
[[ "$version" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || die "Invalid D3DMetal version: $version"
[[ -d "$source_path" || ( -f "$source_path" && "$source_path" == *.dmg ) ]] ||
    die "Supply the Apple Game Porting Toolkit DMG or an extracted folder."

scratch="$(mktemp -d "$build/gptk-import.XXXXXXXX")"
mounted=()
pending=
cleanup() {
    local i mounted_left=0
    for ((i=${#mounted[@]}-1; i>=0; i--)); do
        hdiutil detach "${mounted[i]}" >&2 || mounted_left=1
    done
    [[ "$mounted_left" == 1 ]] || rm -rf "$scratch"
    [[ -z "$pending" ]] || rm -rf "$pending"
    return "$mounted_left"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

attach() {
    local dmg="$1" point="$2"
    mkdir "$point"
    hdiutil attach -nobrowse -readonly -mountpoint "$point" "$dmg" < <(/usr/bin/yes) >&2
    mounted+=("$point")
}

component_root() {
    local root="$1" candidate
    for candidate in "$root" "$root/redist/lib"; do
        if [[ -f "$candidate/external/libd3dshared.dylib" &&
              -f "$candidate/external/D3DMetal.framework/D3DMetal" &&
              -d "$candidate/wine/x86_64-windows" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

if [[ -f "$source_path" ]]; then
    attach "$source_path" "$scratch/outer"
    source_path="$scratch/outer"
fi
if ! component="$(component_root "$source_path")"; then
    images=()
    while IFS= read -r -d '' image; do
        images+=("$image")
    done < <(find "$source_path" -maxdepth 3 -type f -iname '*evaluation*environment*.dmg' -print0)
    [[ ${#images[@]} == 1 ]] || die "Could not identify one Apple evaluation environment in $source_path."
    attach "${images[0]}" "$scratch/evaluation"
    component="$(component_root "$scratch/evaluation")" ||
        die "The evaluation image is missing redist/lib/{external,wine}."
fi

pe="$component/wine/x86_64-windows"
framework="$component/external/D3DMetal.framework"
for name in d3d11 d3d12 dxgi; do
    [[ -f "$pe/$name.dll" ]] || die "Missing D3DMetal $name.dll"
    file -b "$pe/$name.dll" | grep -Eq 'PE32\+.*x86-64' || die "Expected x86_64 in $name.dll"
done
lipo -verify_arch x86_64 "$component/external/libd3dshared.dylib"
lipo -verify_arch x86_64 "$framework/D3DMetal"
/usr/bin/python3 - "$framework" <<'PY'
from pathlib import Path
import sys

framework = Path(sys.argv[1]).resolve(strict=True)
for path in framework.rglob("*"):
    if path.is_symlink() and not path.resolve(strict=True).is_relative_to(framework):
        sys.exit(f"Framework symlink points outside the framework: {path}")
PY

destination="$import_home/Library/Application Support/OpenWindow/Components/d3dmetal"
mkdir -p "$destination"
pending="$(mktemp -d "$destination/.$version.XXXXXXXX")"
mkdir -p "$pending/external" "$pending/wine/"{x86_64-windows,x86_64-unix}
ditto "$framework" "$pending/external/D3DMetal.framework"
cp -p "$component/external/libd3dshared.dylib" "$pending/external/"
for name in d3d10 d3d11 d3d12 d3d12core dxgi nvapi64 nvngx nvngx-on-metalfx atidxx64; do
    if [[ -f "$pe/$name.dll" ]]; then
        cp -p "$pe/$name.dll" "$pending/wine/x86_64-windows/"
        ln -s "../../external/libd3dshared.dylib" "$pending/wine/x86_64-unix/$name.so"
    fi
done

if [[ ! -e "$pending/wine/x86_64-windows/nvngx.dll" &&
      -f "$pending/wine/x86_64-windows/nvngx-on-metalfx.dll" ]]; then
    ln -s nvngx-on-metalfx.dll "$pending/wine/x86_64-windows/nvngx.dll"
    ln -s ../../external/libd3dshared.dylib "$pending/wine/x86_64-unix/nvngx.so"
fi
evaluation_root="$(cd "$component/../.." && pwd -P)"
for notice in "$evaluation_root/License.rtf" "$source_path/License.rtf"; do
    if [[ -f "$notice" ]]; then
        cp -p "$notice" "$pending/License.rtf"
        break
    fi
done

target="$destination/$version"
/usr/bin/python3 - "$pending" "$target" <<'PYTHON'
import filecmp
import os
from pathlib import Path
import sys

pending, target = map(Path, sys.argv[1:])
if not os.path.lexists(target):
    os.rename(pending, target)
    sys.exit(0)

def same_entry(left, right):
    if left.is_symlink() or right.is_symlink():
        return left.is_symlink() and right.is_symlink() and os.readlink(left) == os.readlink(right)
    if left.is_file() and right.is_file():
        return filecmp.cmp(left, right, shallow=False)
    return left.is_dir() and right.is_dir()

left_paths = sorted(path.relative_to(pending) for path in pending.rglob("*"))
right_paths = sorted(path.relative_to(target) for path in target.rglob("*")) if not target.is_symlink() else []
if left_paths != right_paths or not all(same_entry(pending / path, target / path) for path in left_paths):
    sys.exit(f"Import destination already exists with different contents: {target}")
PYTHON
printf '%s\n' "$target"
