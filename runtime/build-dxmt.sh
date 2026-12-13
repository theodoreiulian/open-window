#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
"$runtime_scripts/fetch.sh"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
# Do not let an extracted upstream tree discover Open Window's enclosing Git
# checkout. Keep build dates fixed to the pinned DXMT commit's committer date.
export GIT_CEILING_DIRECTORIES="$work"
export SOURCE_DATE_EPOCH=1796711275 ZERO_AR_DATE=1

# Xcode 26+ unbundles Metal. Unpack Apple's public asset locally; never install
# it with xcodebuild/MobileAsset, which writes outside the build footprint.
metal="$build/tools/Metal.xctoolchain"
metal_digest="$(awk -F '|' '$1 == "dxmt-metal" {print $4}' "$lock")"
if [[ "$(cat "$metal/.source-sha256" 2>/dev/null || true)" != "$metal_digest" ]]; then
    metal_source="$work/metal-toolchain-27B47"
    rm -rf "$metal_source"
    mkdir -p "$metal_source" "$build/tmp/metal-empty" "$build/tmp/metal-mount"
    # Public archive key from Apple's asset catalog, not a user credential.
    /usr/bin/aa patch -i "$cache/$(archive_for dxmt-metal)" \
        -src "$build/tmp/metal-empty" -dst "$metal_source" \
        -key-value base64:zIZ89LUdcdQ66mceeKpURt8POdwcLIu57HoZzQrxsPI=
    hdiutil attach -readonly -nobrowse -mountpoint "$build/tmp/metal-mount" \
        "$metal_source/AssetData/Restore/022-22476-056.dmg" >/dev/null
    trap 'hdiutil detach "$build/tmp/metal-mount" >/dev/null 2>&1 || true' EXIT
    rm -rf "$metal"
    cp -Rp "$build/tmp/metal-mount/Metal.xctoolchain" "$metal"
    hdiutil detach "$build/tmp/metal-mount" >/dev/null
    trap - EXIT
    printf '%s\n' "$metal_digest" > "$metal/.source-sha256"
fi
mkdir -p "$build/tools/dxmt-bin"
cat > "$build/tools/dxmt-bin/xcrun" <<'SHIM'
#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == -sdk && "${2:-}" == macosx && ( "${3:-}" == metal || "${3:-}" == metallib ) ]]; then
    tools="$(cd "$(dirname "$0")/.." && pwd -P)"
    command="$3"
    shift 3
    if [[ "$command" == metal ]]; then
        # Metal ignores Clang's prefix maps for air.source_file_name. Compile
        # through stdin so embedded AIR does not disclose the checkout path.
        input= arguments=()
        for argument in "$@"; do
            if [[ "$argument" == *.metal ]]; then
                input="$argument"
                arguments+=(-x metal -)
            else
                arguments+=("$argument")
            fi
        done
        if [[ -n "$input" ]]; then
            exec "$tools/Metal.xctoolchain/usr/bin/metal" "${arguments[@]}" \
                -I"$(dirname "$input")" < "$input"
        fi
    fi
    exec "$tools/Metal.xctoolchain/usr/bin/$command" "$@"
fi
exec /usr/bin/xcrun "$@"
SHIM
chmod +x "$build/tools/dxmt-bin/xcrun"
export PATH="$build/tools/dxmt-bin:$PATH"

for tool in cmake ninja; do
    command -v "$tool" >/dev/null || die "Missing $tool (see runtime/BUILD_DEPS.md)."
done
extract "$(archive_for llvm-mingw)" llvm-mingw-20261202-ucrt-macos-universal
extract "$(archive_for meson)" meson-1.10.0
extract "$(archive_for dxmt-llvm)" llvm-15.0.7.src
extract "$(archive_for dxmt-llvm-cmake)" cmake-15.0.7.src
# LLVM's standalone source archive expects these sibling CMake modules.
ln -sfn cmake-15.0.7.src "$work/cmake"

llvm="$build/tools/dxmt-llvm"
llvm_build="$build/dxmt-llvm-build"
llvm_fingerprint="$( { awk -F '|' '$1 ~ /^dxmt-llvm/ {print}' "$lock"; cat "$0"; /usr/bin/clang --version; xcrun --sdk macosx --show-sdk-version; cmake --version; ninja --version; } | shasum -a 256)"
if [[ "$(cat "$llvm/.built" 2>/dev/null || true)" != "$llvm_fingerprint" ]]; then
    rm -rf "$llvm"
    cmake -S "$work/llvm-15.0.7.src" -B "$llvm_build" -G Ninja \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_INSTALL_PREFIX="$llvm" -DCMAKE_OSX_ARCHITECTURES=x86_64 \
        -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++ \
        -DPython3_EXECUTABLE=/usr/bin/python3 \
        -DCMAKE_OSX_SYSROOT="$SDKROOT" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DLLVM_HOST_TRIPLE=x86_64-apple-darwin \
        -DCMAKE_BUILD_TYPE=Release -DLLVM_ENABLE_ASSERTIONS=ON \
        -DLLVM_APPEND_VC_REV=OFF \
        -DCMAKE_CXX_FLAGS="-D_LIBCPP_KEEP_TRANSITIVE_INCLUDES_LLVM23 $prefix_map" \
        -DCMAKE_C_FLAGS="$prefix_map" -DLLVM_ENABLE_ZSTD=OFF \
        -DLLVM_TARGETS_TO_BUILD= -DLLVM_BUILD_TOOLS=OFF \
        -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_TESTS=OFF \
        -DBUG_REPORT_URL=https://github.com/3Shain/dxmt -DPACKAGE_VENDOR=DXMT \
        -DLLVM_VERSION_PRINTER_SHOW_HOST_TARGET_INFO=OFF
    cmake --build "$llvm_build" --parallel "$jobs"
    cmake --install "$llvm_build"
    printf '%s\n' "$llvm_fingerprint" > "$llvm/.built"
fi

[[ -x "$build/wine-build/tools/winebuild/winebuild" ]] || die "Run runtime/build-wine.sh first."
commit="$(awk -F '|' '$1 == "dxmt" {print $2}' "$lock")"
source_dir="$work/dxmt-$commit"
fingerprint="$( { cat "$lock" "$0" "$runtime_scripts/patches/"dxmt-*.patch "$llvm/.built"; cat "$build/wine-build/.configured"; } | shasum -a 256)"
if [[ "$(cat "$build/dxmt-build/.configured" 2>/dev/null || true)" != "$fingerprint" ]]; then
    rm -rf "$source_dir" "$build/dxmt-build" "$build/dxmt-build32" "$build/dxmt-install"
    tar xf "$cache/$(archive_for dxmt)" -C "$work"
    tar xf "$cache/$(archive_for dxmt-directx)" -C "$source_dir/include/native/directx" --strip-components 1
    tar xf "$cache/$(archive_for dxmt-nvapi)" -C "$source_dir/external/nvapi" --strip-components 1
    for patch in "$runtime_scripts/patches/"dxmt-*.patch; do
        /usr/bin/patch -f -p1 -d "$source_dir" < "$patch"
    done
    # Tar archives have no git metadata. Never inherit this repository's git describe.
    printf '#pragma once\n#define DXMT_VERSION "v0.81-ow-%s"\n' "$commit" > "$source_dir/version.h.in"
    export PATH="$mingw:$PATH"
    export CC=/usr/bin/clang CXX=/usr/bin/clang++
    export CC_FOR_BUILD=/usr/bin/clang CXX_FOR_BUILD=/usr/bin/clang++
    export CFLAGS_FOR_BUILD="$prefix_map" CXXFLAGS_FOR_BUILD="$prefix_map -D_LIBCPP_KEEP_TRANSITIVE_INCLUDES_LLVM23"
    export CFLAGS="$prefix_map" CXXFLAGS="$prefix_map -D_LIBCPP_KEEP_TRANSITIVE_INCLUDES_LLVM23"
    meson=(/usr/bin/python3 "$work/meson-1.10.0/meson.py")
    "${meson[@]}" setup "$build/dxmt-build" "$source_dir" \
        --cross-file "$source_dir/build-win64.txt" --buildtype release --strip \
        --prefix "$build/dxmt-install" -Dnative_llvm_path="$llvm" \
        -Dc_link_args=-Wl,--no-insert-timestamp -Dcpp_link_args=-Wl,--no-insert-timestamp \
        -Dwine_build_path="$build/wine-build" -Denable_nvapi=true -Denable_nvngx=true
    "${meson[@]}" setup "$build/dxmt-build32" "$source_dir" \
        --cross-file "$source_dir/build-win32.txt" --buildtype release --strip \
        -Dc_link_args=-Wl,--no-insert-timestamp -Dcpp_link_args=-Wl,--no-insert-timestamp \
        --prefix "$build/dxmt-install" -Dwine_build_path="$build/wine-build"
    printf '%s\n' "$fingerprint" > "$build/dxmt-build/.configured"
fi
export PATH="$mingw:$PATH"
meson=(/usr/bin/python3 "$work/meson-1.10.0/meson.py")
for tree in "$build/dxmt-build" "$build/dxmt-build32"; do
    "${meson[@]}" compile -C "$tree" -j "$jobs"
    "${meson[@]}" install -C "$tree" --no-rebuild
done
# Match precisely the three release directories consumed by assemble.sh.
find "$build/dxmt-install" -name '*.a' -delete
for arch in x86_64-windows i386-windows x86_64-unix; do
    [[ -d "$build/dxmt-install/$arch" ]] || die "Missing DXMT output $arch."
done
printf '%s\n' "$fingerprint" > "$build/dxmt-install/.built"
/usr/bin/python3 - "$build/dxmt-install/build-info.json" <<'PYINFO'
import json, subprocess, sys

def version(*args):
    return subprocess.check_output(args, text=True).splitlines()[0]

info = dict(compiler=version('/usr/bin/clang', '--version'),
            sdk=version('xcrun', '--sdk', 'macosx', '--show-sdk-version'),
            cmake=version('cmake', '--version'), ninja=version('ninja', '--version'),
            python=version('/usr/bin/python3', '--version'),
            llvm='15.0.7', meson='1.10.0', buildType='release',
            llvmAssertions=True, windowsCompiler='llvm-mingw-20261202')
info['sourceDateEpoch'] = 1796711275
info['peTimestamps'] = 0
info['metal'] = version(str(__import__('pathlib').Path(sys.argv[1]).parents[1] / 'tools/Metal.xctoolchain/usr/bin/metal'), '--version')
with open(sys.argv[1], 'w') as f:
    json.dump(info, f, indent=2, sort_keys=True)
    f.write('\n')
PYINFO
echo "$build/dxmt-install"
