#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
"$runtime_scripts/fetch.sh"
wine="$build/wine-install"
[[ -x "$wine/bin/wine" && -x "$wine/bin/wineserver" && -d "$deps/lib" ]] ||
    die "Run runtime/build-wine.sh before assembly."

"$runtime_scripts/build-dxmt.sh"
dxvk_archive="$(archive_for dxvk)"
dxvk_unpacked="${dxvk_archive%.tar.gz}"
extract "$dxvk_archive" "$dxvk_unpacked"
mkdir -p "$build/dist"
stage="$(mktemp -d "$build/dist/.runtime.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/bin" "$stage/lib/graphics" "$stage/share"
cp -p "$wine/bin/wine" "$wine/bin/wineserver" "$stage/bin/"
cp -Rp "$wine/lib/wine" "$stage/lib/"
# Ship the PE modules without DWARF, as CrossOver does (the build tree keeps it for
# debugging). When a program initialises symbol handling, Wine's dbghelp parses the
# DWARF of every loaded module: Steep spent 2 s on it and then divided by zero on a
# clang DW_OP_div location expression. See docs/STEEP.md.
[[ -x "$mingw/llvm-strip" ]] || die "Missing $mingw/llvm-strip. Run runtime/build-wine.sh first."
for module in "$stage/lib/wine/i386-windows/"* "$stage/lib/wine/x86_64-windows/"*; do
    [[ -f "$module" && "$(head -c 2 "$module")" == MZ ]] || continue
    "$mingw/llvm-strip" --strip-debug "$module"
done
cp -Rp "$wine/share/wine" "$stage/share/"
/usr/bin/python3 - "$stage/share/wine/wine.inf" <<'PY'
from pathlib import Path
import sys

inf = Path(sys.argv[1])
text = inf.read_text()
for section in ("[FakeDlls]\n", "[FakeDllsWow64]\n"):
    assert section in text, f"Missing {section.strip()} in {inf}"
    entry = f"{section}11,,winemetal.dll,*\n"
    if entry not in text:
        text = text.replace(section, entry, 1)
inf.write_text(text)
PY
cp -Rp "$deps/lib/"*.dylib "$stage/lib/"
# The release is universal. The host runtime is wholly x86_64 under Rosetta.
lipo -thin x86_64 "$moltenvk" -output "$stage/lib/libMoltenVK.dylib"

dxmt="$stage/lib/graphics/dxmt"
dxvk="$stage/lib/graphics/dxvk"
mkdir -p "$dxmt"
for arch in x86_64-windows i386-windows x86_64-unix; do
    cp -Rp "$build/dxmt-install/$arch" "$dxmt/"
done
for arch in x86_64-windows i386-windows; do
    mkdir -p "$dxvk/$arch"
    for name in d3d10core d3d11; do
        cp -p "$work/$dxvk_unpacked/$arch/$name.dll" "$dxvk/$arch/"
    done
done

unix="$stage/lib/wine/x86_64-unix"
/usr/bin/clang -arch x86_64 -Wall -Wextra -Werror -DWINE_UNIX_LIB -fshort-wchar \
    -I"$build/wine-build/include" -I"$work/sources/wine/include" \
    -dynamiclib -install_name @rpath/cxcompatdb.so -Wl,-rpath,@loader_path \
    "$runtime_scripts/owcompat/owcompat.c" "$unix/ntdll.so" \
    -framework Foundation -framework CoreFoundation -lobjc -o "$unix/cxcompatdb.so"

cp -Rp "$runtime_scripts/licenses" "$stage/"
/usr/bin/python3 "$runtime_scripts/relocate-macho.py" --rewrite "$stage"
/usr/bin/python3 - "$lock" "$stage/manifest.json" "$stage" "$runtime_scripts" <<'PY'
import hashlib
import json
from pathlib import Path
import plistlib
import sys

stage, scripts = Path(sys.argv[3]), Path(sys.argv[4])


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def shipped(root, stems=None):
    """Map each architecture directory under root to the files it ships.

    With stems, list only those PE modules from the *-windows directories."""
    result = {}
    for arch in sorted(path for path in root.iterdir() if path.is_dir()):
        if stems is not None and not arch.name.endswith("-windows"):
            continue
        files = sorted(path.name for path in arch.iterdir()
                       if path.is_file() and (stems is None or path.stem in stems))
        if files:
            result[arch.name] = files
    return result


def windows_archs(files):
    return sorted(name.split("-")[0] for name, modules in files.items() if name.endswith("-windows") and modules)


licenses = {
    "wine": "LGPL-2.1-or-later",
    "gmp": "LGPL-3.0-or-later OR GPL-2.0-or-later",
    "gnutls": "LGPL-2.1-or-later",
    "freetype": "FTL",
    "nettle": "LGPL-3.0-or-later OR GPL-2.0-or-later",
    "sdl2": "Zlib",
    "libinotify": "MIT",
    "dxmt": "LGPL-2.1-or-later",
    "dxvk": "Zlib",
    "moltenvk": "Apache-2.0",
    "owcompat": "MIT",
}
components = {}
build_inputs = {}
for line in Path(sys.argv[1]).read_text().splitlines():
    if not line or line.startswith("#"):
        continue
    name, version, archive, digest, url = line.split("|")
    entry = dict(version=version, filename=archive, sha256=digest, sourceURL=url)
    target = build_inputs if name in ("llvm-mingw", "bison", "meson") or name.startswith("dxmt-") else components
    target[name] = entry
for name, version in (("gmp", "6.3.0"), ("gnutls", "3.8.3")):
    components[name] = dict(components["wine"], version=version, sourcePath=f"sources/gnutls/{name}")
# Version 1 of the compatibility database in BACKENDS.md, and the entry fields the resolver applies.
components["owcompat"] = dict(version="1", sourcePath="runtime/owcompat/owcompat.c",
                              sha256=sha256(scripts / "owcompat/owcompat.c"),
                              installedAs="lib/wine/x86_64-unix/cxcompatdb.so",
                              ruleFields=["appendArguments", "dllOverrides", "env", "graphicsBackend"],
                              matchFields=["exeName", "steamAppID"])
for name, entry in components.items():
    entry["license"] = licenses[name]
components["wine"]["patches"] = [dict(file=f"runtime/patches/{patch.name}", sha256=sha256(patch))
                                  for patch in sorted((scripts / "patches").glob("wine-*.patch"))]
build_inputs["dxmt-llvm"]["license"] = "Apache-2.0 WITH LLVM-exception"
build_inputs["dxmt-directx"]["licenseNotice"] = "licenses/DXMT-DirectX-headers.txt"
build_inputs["dxmt-nvapi"]["license"] = "MIT"
components["dxmt"]["minimumMacOS"] = "15.0"
components["dxmt"]["sourceCommit"] = components["dxmt"]["version"]
components["dxmt"]["upstreamVersion"] = "0.81"
components["dxmt"]["build"] = json.loads((scripts.parent / ".build/dxmt-install/build-info.json").read_text())
components["dxmt"]["sourceCode"] = "https://github.com/3Shain/dxmt/tree/" + components["dxmt"]["sourceCommit"]
components["dxmt"]["patches"] = [dict(file=f"runtime/patches/{patch.name}", sha256=sha256(patch))
                                  for patch in sorted((scripts / "patches").glob("dxmt-*.patch"))]
components["dxvk"]["sourceCode"] = "https://github.com/Gcenx/DXVK-macOS/tree/v1.10.3-20230507-repack"
components["moltenvk"]["sourceCode"] = "https://github.com/KhronosGroup/MoltenVK/tree/v1.4.2"
components["moltenvk"]["architectures"] = ["x86_64"]

# Generated from the staged tree so the manifest lists exactly what ships.
wined3d_files = shipped(stage / "lib/wine", {"d3d8", "d3d9", "d3d10", "d3d10_1", "d3d10core", "d3d11", "dxgi",
                                             "wined3d"})
dxmt_files = shipped(stage / "lib/graphics/dxmt")
dxvk_files = shipped(stage / "lib/graphics/dxvk")
graphics = {
    "wined3d": dict(component="wine", root="lib/wine", architectures=windows_archs(wined3d_files),
                    files=wined3d_files),
    "dxmt": dict(component="dxmt", root="lib/graphics/dxmt", architectures=windows_archs(dxmt_files),
                 minimumMacOS="15.0", files=dxmt_files),
    "dxvk": dict(component="dxvk", root="lib/graphics/dxvk", architectures=windows_archs(dxvk_files),
                 files=dxvk_files),
    "d3dmetal": dict(userImported=True, root="wine", rootRelativeTo="OW_D3DMETAL_ROOT", architectures=["x86_64"]),
}
loader = (stage / "lib/wine/x86_64-unix/wine").read_bytes()
start = loader.index(b"<?xml")
loader_info = plistlib.loads(loader[start:loader.index(b"</plist>", start) + len(b"</plist>")])
bundle_id = loader_info["CFBundleIdentifier"]
assert not bundle_id.startswith("com.codeweavers."), f"The Wine loader still identifies as {bundle_id}"
fallback = {
    "auto": ["d3dmetal", "dxmt", "wined3d"],
    "d3dmetal": ["d3dmetal", "dxmt", "wined3d"],
    "dxmt": ["dxmt", "wined3d"],
    "dxvk": ["dxvk", "d3dmetal", "dxmt", "wined3d"],
    "wined3d": ["wined3d"],
}
manifest = dict(schemaVersion=1, version=components["wine"]["version"], arch="x86_64", minimumMacOS="14.0",
                windowsArchitectures=["i386", "x86_64"], components=components, buildInputs=build_inputs,
                loaderBundleIdentifier=bundle_id,
                graphicsBackends=graphics, graphicsFallback=fallback)
Path(sys.argv[2]).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
PY

chmod 755 "$stage"
destination="$build/dist/runtime"
if [[ -d "$destination" ]]; then
    mv "$destination" "$stage.previous"
fi
if ! mv "$stage" "$destination"; then
    [[ ! -d "$stage.previous" ]] || mv "$stage.previous" "$destination"
    die "Could not publish runtime."
fi
rm -rf "$stage.previous"
printf '%s\n' "$destination"
