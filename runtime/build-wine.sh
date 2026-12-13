#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
"$runtime_scripts/build-deps.sh"

extract "$(archive_for bison)" bison-3.8.2
bison="$build/tools/bison/bin/bison"
if [[ ! -x "$bison" ]]; then
    (
        mkdir -p "$build/bison-build"
        cd "$build/bison-build"
        "$work/bison-3.8.2/configure" --prefix="$build/tools/bison" --disable-nls
        make -j "$jobs"
        make install
    )
fi
export BISON="$bison"

wine_source="$work/sources/wine"
# The build stamp invalidates configure when the lock, flags or patch change.
fingerprint="$(cat "$lock" "$0" "$runtime_scripts/patches/"wine-*.patch | shasum -a 256)"
if [[ "$(cat "$build/wine-build/.configured" 2>/dev/null || true)" != "$fingerprint" ]]; then
    rm -rf "$build/wine-build" "$wine_source"
    mkdir -p "$build/wine-build"
    tar xf "$cache/$(archive_for wine)" -C "$work" sources/wine
    for patch in "$runtime_scripts/patches/"wine-*.patch; do
        /usr/bin/patch -f -p1 -d "$wine_source" < "$patch"
    done
    cd "$build/wine-build"
    export PATH="$mingw:$PATH"
    # PE modules keep their DWARF, so map debug paths as well as __FILE__ there.
    export PKG_CONFIG_LIBDIR="$deps/lib/pkgconfig" PKG_CONFIG_PATH=
    /usr/bin/arch -x86_64 /bin/bash "$wine_source/configure" \
        --prefix=/ --bindir=/bin --libdir=/lib --datarootdir=/share \
        --enable-archs=i386,x86_64 --with-mingw=llvm-mingw --disable-tests --without-x --without-wayland \
        --without-gstreamer --without-ffmpeg --without-gettext \
        --with-coreaudio --with-freetype --with-gnutls --with-sdl --with-inotify \
        --with-vulkan \
        CC="/usr/bin/clang -arch x86_64" CXX="/usr/bin/clang++ -arch x86_64" \
        CPPFLAGS="-I$deps/include $prefix_map" CROSSCFLAGS="-g -O2 -ffile-prefix-map=$build/=" \
        LDFLAGS="-L$deps/lib -Wl,-headerpad_max_install_names -Wl,-rpath,@executable_path/../lib"

    # Configure probes the real files and records bare dylib names on macOS.
    # Use dyld run paths for the dlopen calls, including from detached .app launches.
    sed -E -i '' 's/(#define SONAME_LIB(FREETYPE|GNUTLS|SDL2|VULKAN|MOLTENVK) ")lib/\1@rpath\/lib/' include/config.h
    for lib in FREETYPE GNUTLS SDL2 VULKAN; do
        grep -q "^#define SONAME_LIB$lib \"@rpath/" include/config.h ||
            die "Wine did not detect the bundled $lib"
    done
    printf '%s\n' "$fingerprint" > .configured
fi

export PATH="$mingw:$PATH"
cd "$build/wine-build"
make -j "$jobs"
stage="$(mktemp -d "$build/wine-install.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
make -j "$jobs" install-lib DESTDIR="$stage"
rm -rf "$build/wine-install"
mv "$stage" "$build/wine-install"
