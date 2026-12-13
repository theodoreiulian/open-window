#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
prepare_inputs
extract "$(archive_for nettle)" nettle-3.10.2
extract "$(archive_for freetype)" freetype-2.14.2
extract "$(archive_for sdl2)" SDL2-2.32.10
extract "$(archive_for libinotify)" libinotify-20240724

mkdir -p "$deps"
export CC="clang -arch x86_64" CXX="clang++ -arch x86_64"
# Record __FILE__ relative to .build so the shipped libraries carry no build path.
export CPPFLAGS="-I$deps/include $prefix_map" LDFLAGS="-L$deps/lib"
export PKG_CONFIG_LIBDIR="$deps/lib/pkgconfig" PKG_CONFIG_PATH=
host=x86_64-apple-darwin

build_dep() (
    local name="$1" source="$2" stamp
    shift 2
    # Rebuild when the compiler or configure flags change.
    stamp="$(printf '%s\n' "$CC" "$CPPFLAGS" "$LDFLAGS" "$*" | shasum -a 256)"
    [[ "$(cat "$deps/.$name-built" 2>/dev/null || true)" != "$stamp" ]] || return 0
    rm -rf "$build/deps-build/$name"
    mkdir -p "$build/deps-build/$name"
    cd "$build/deps-build/$name"
    if [[ "$name" == libinotify ]]; then
        cp "$source/libinotify.sym" .
    fi
    "$source/configure" --prefix="$deps" --host="$host" --build="$host" "$@"
    make -j "$jobs"
    make install
    printf '%s\n' "$stamp" > "$deps/.$name-built"
)

build_dep freetype "$work/freetype-2.14.2" --without-brotli --without-harfbuzz --without-png
build_dep gmp "$work/sources/gnutls/gmp" --disable-cxx
build_dep nettle "$work/nettle-3.10.2" --disable-static
NETTLE_LIBS="-lnettle" HOGWEED_LIBS="-lhogweed -lgmp" build_dep gnutls "$work/sources/gnutls/gnutls" \
    --disable-doc --disable-gost --disable-libdane --disable-tools --disable-tests --disable-nls --disable-cxx \
    --with-included-libtasn1 --with-included-unistring --without-idn --without-p11-kit \
    --without-tpm --without-tpm2 --without-zlib --without-brotli --without-zstd
build_dep sdl2 "$work/SDL2-2.32.10" --disable-static --disable-video-x11
ac_cv_func_fdclosedir=no build_dep libinotify "$work/libinotify-20240724" --disable-static
cp -f "$moltenvk" "$deps/lib/libMoltenVK.dylib"
