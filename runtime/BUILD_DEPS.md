# Build the Open Window runtime

Use an Apple Silicon Mac with macOS 14 or newer, Rosetta 2 and Xcode selected by
`xcode-select`. The build uses Xcode clang for the x86_64 macOS parts and the
pinned llvm-mingw toolchain for the i386 and x86_64 Windows parts. Bison 3.8.2 is pinned and built locally. Flex, Make, Python 3, Perl and the
Mach-O tools come from macOS/Xcode.

```sh
runtime/fetch.sh
mkdir -p .build/logs
runtime/build-wine.sh > .build/logs/build-wine.log 2>&1 &
build_pid=$!
wait "$build_pid"
runtime/build-dxmt.sh > .build/logs/build-dxmt.log 2>&1
runtime/assemble.sh
OW_D3DMETAL_VERSION=3.0 runtime/smoke-test.sh
```

`build-wine.sh` calls `build-deps.sh`. You can also run the dependency build
by itself. Set `OW_JOBS` to limit parallel compiler jobs. The scripts verify
cached archives against [sources.lock](sources.lock). They reuse a completed
dependency build while its compiler and configure flags are unchanged, and
the Wine build while `sources.lock`, `build-wine.sh` and the patches are
unchanged. Remove `.build/deps`, `.build/deps-build` and `.build/wine-build`
to rebuild from the cached inputs with a different Xcode or SDK. Build and
smoke logs, extracted sources, staged dependencies and binaries are all under
`.build/`.

Compiles pass `-fmacro-prefix-map=<repo>/.build/=` so `__FILE__` strings are
relative, and assembly runs `strip -S` on every Mach-O to drop the debug map.
`relocate-macho.py` fails if any shipped file contains `/.build/` or the
runtime's absolute path. Two inert search-path literals remain: wineserver's
fallback `/usr/local/share/wine/nls` (read only if the runtime's own
`share/wine/nls` is missing) and crypt32's Unix certificate directory list
(scanned only if the macOS keychain yields no root certificates).

`runtime/patches/wine-*.patch` are the Open Window Wine patches, applied in name
order:

| Patch | Purpose |
| --- | --- |
| `wine-loader-identity.patch` | Gives the loader the `dev.openwindow.OpenWindow.wineloader` bundle identity instead of CrossOver's |
| `wine-prefix-footprint.patch` | Keeps wineserver state in the prefix and drops the `Z:` drive |
| `wine-syscall-narrow-args.patch` | Routes the 38 ntdll and 8 win32u x86_64 syscalls that take `BOOLEAN`, `BYTE`, `WORD` or `WCHAR` arguments through full-width wrappers on the Unix side |
| `wine-user-name.patch` | Takes CrossOver's fixed Windows user name (Hack 12735, `crossover`) from `OW_WINDOWS_USER` when it is set to a valid name |

llvm-mingw clang stores such arguments without extending them, as the
Win64 ABI allows. Apple clang's SysV code for the Unix side assumes callers
extended them to 32 bits, so stale upper bytes read as `TRUE`.
`NtQueryDirectoryObject` then restarts on every call and `GetLogicalDrives`
can loop forever. CrossOver avoids this by building its PE side with GCC.
The wrappers also protect against game code that calls `Nt*` functions
directly. Regenerate the patch with
`runtime/patches/tools/gen-syscall-narrow-args.py <wine-src> <out-dir>`
when the Wine source changes.

## Homebrew

| Formula | Role | Removal command if installed for this build |
| --- | --- | --- |
| `cmake` (4.4.4 tested) | Configures DXMT's private LLVM 15.0.7 build (minimum 3.27). | `brew uninstall cmake` |
| `ninja` (1.13.2 tested) | Builds LLVM and DXMT. | `brew uninstall ninja` |
| `pkgconf` | `pkg-config` reads metadata from `.build/deps/lib/pkgconfig`. The executable runs on the build Mac. | `brew uninstall pkgconf` |
| `coreutils` | The build on the reference Mac detected the existing `gmkdir`. Configure can use macOS `mkdir` in its place. | `brew uninstall coreutils` |
| `gettext` | GnuTLS configure detected the existing `msgfmt`, `msgmerge` and `xgettext`. Wine translations and GnuTLS NLS are disabled for this build. | `brew uninstall gettext` |

The reference Mac already had these formulas. Building the runtime does not
run Homebrew. On a clean Mac, install `pkgconf` with
`/opt/homebrew/bin/brew install pkgconf` if needed. The staged libraries are
compiled with `clang -arch x86_64` from pinned sources. FreeType, Nettle, SDL2
and libinotify have their own archives. GMP and GnuTLS come from the
CodeWeavers archive. GnuTLS uses its included libtasn1 and libunistring.
MoltenVK comes from the Khronos macOS release and is thinned to x86_64 during
assembly. The runtime has no Homebrew dylib dependencies.

## DXMT source build

`build-dxmt.sh` replaces the prebuilt DXMT release. `sources.lock` pins the
v0.81 source commit `ca4f7fb1865e8b5bf4e09026ed1763898b2e6709`, both git
submodules (DirectX headers and NVAPI), Meson 1.10.0, LLVM 15.0.7 and LLVM's
sibling CMake modules, and Apple Metal toolchain 27B47, with archive SHA-256 digests. Upstream `main` was
identical to v0.81 when checked on 2026-12-12; issue #244 was still open.

The script builds the x86_64 LLVM static libraries used by airconv under
`.build/dxmt-llvm-build`, installing into `.build/tools/dxmt-llvm`. It uses
Xcode clang, the private Metal compiler, system Python 3 (Meson runs directly from its pinned source;
no pip or global installation), CMake and Ninja. LLVM assertions and the
release compiler options follow DXMT's CI. llvm-mingw and the local Wine
build supply the Windows compiler, import libraries and winebuild. LLVM is
statically linked into winemetal.so; no Homebrew libraries ship. The LLVM,
DirectX header and NVAPI notices are retained in `runtime/licenses/`.

On Xcode 26 and later, Metal is an optional component. The script downloads
Apple's public 27B47 asset directly from its CDN, verifies its SHA-256, uses
macOS `aa patch` with the public catalog key, mounts its enclosed DMG read-only
under `.build/tmp`, and copies `Metal.xctoolchain` into `.build/tools`.
A local xcrun shim selects only that compiler and metallib; SDK queries still
use Xcode. Metal ignores Clang prefix maps for its `air.source_file_name`
metadata, so the shim supplies each shader through stdin (with its include
directory preserved), avoiding absolute source paths in embedded AIR. No global installation is needed, and `xcodebuild -downloadComponent`
is deliberately avoided because it updates the system asset catalog even
when an export directory is supplied. The reference build uses macOS 27.0.1,
Xcode 27.2 and SDK 27.2; the shipped runtime minimum remains macOS 14 (DXMT 15).

DXMT's 64-bit and WoW64 build trees are `.build/dxmt-build{,32}`. Output in
`.build/dxmt-install/{x86_64-windows,i386-windows,x86_64-unix}` matches the
release layout; `assemble.sh` builds it and copies those three directories.
Build stamps include toolchain information, inputs and patches. Builds fix
`SOURCE_DATE_EPOCH` to the DXMT commit date, set `ZERO_AR_DATE`, zero PE linker
timestamps, and prevent extracted trees from discovering the enclosing Git
checkout. LLVM's appended VCS revision is disabled. A repeated link and Wine
builtin marking of d3d10core.dll produced a byte-identical result on the
reference toolchain; this is not a claim of identical output across SDKs. The runtime
manifest records the source commit and hashes of `dxmt-*.patch` separately
from Wine patches. Tarball builds embed that DXMT commit in the version
string instead of discovering Open Window's enclosing Git repository.

`dxmt-steep-msaa.patch` independently implements the workaround described in
upstream #244 / closed PR #243. A built-in Steep profile enables fallback
from an unsupported sample count to the highest supported lower count,
queried with `supportsTextureSampleCount`; supported counts are unchanged.
Other games keep upstream behavior. `CheckMultisampleQualityLevels` and its
Device2 version use the same resolver. `CheckFeatureSupport` format flags
have no sample-count parameter, so remain unchanged. Smoke tests check the
format flags and count queries, then clear, draw a shader triangle, resolve and read back pixels at
1/2/4/8/16/32 samples in both PE architectures, under Metal validation, with
and without the Steep profile. Counts 0 and 33 must fail. The texture sample-count
branch for counts of 1 or less is unchanged; upstream's earlier dimension validation
still rejects count 0 before that branch. The original 43
smoke checks remain, plus these four regressions.

## Wine configuration

CodeWeavers Wine reports its upstream base version, Wine 11.0. The archive
version is 26.3.0. The installed CrossOver reference contains separate
`x86_64-unix`, `x86_64-windows` and `i386-windows` Wine directories.
The build matches those architectures with `--enable-archs=i386,x86_64`.
It retains macdrv, CoreAudio, msync, macOS OpenGL and Vulkan. The configure notice about missing
EGL applies to the EGL path. The native macdrv uses the macOS OpenGL
framework. Wine opens MoltenVK
directly, so it does not need a Vulkan-loader ICD JSON. Assembly makes the
native links relative to the runtime and validates them with `otool -L`.

GStreamer and FFmpeg are disabled. Windows Media Foundation and DirectShow
playback support is limited, so games can have missing cutscenes, intro videos
or other in-game video. Wine Mono and Gecko are absent from this distribution.

The pinned source URLs and component versions are recorded in the runtime
manifest. For redistribution, keep the accompanying notices and make the
corresponding sources and the Open Window Wine patches available alongside
the package. See [licenses](licenses/).

## Import a local Game Porting Toolkit

```sh
runtime/import-d3dmetal.sh 3.0 "/path/to/Game Porting Toolkit.dmg"
OW_D3DMETAL_VERSION=3.0 runtime/smoke-test.sh
```

The importer also accepts the mounted evaluation volume, an extracted toolkit
folder containing the evaluation image, or the `redist/lib` directory itself.
It copies the Apple framework and matching x86_64 PE modules into
`~/Library/Application Support/OpenWindow/Components/d3dmetal/<version>/`.
Pass the installed directory as `OW_D3DMETAL_PATH` to test an explicit import.
D3DMetal is provided by the user's Apple download under its own license.
