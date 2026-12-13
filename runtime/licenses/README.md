# Runtime notices

Wine and DXMT use LGPL-2.1-or-later. DXMT's notice refers to the same LGPL
text carried here for Wine. DXVK-macOS (Gcenx/DXVK-macOS) uses the zlib license
and ships Wine builtin PE modules for D3D10/D3D11.
MoltenVK uses Apache-2.0. FreeType uses the FreeType License. SDL2 uses the
zlib license. libinotify uses MIT. GnuTLS's component notice and the license
texts for the GMP and Nettle dependencies are included here. The Wine source
archive contains per-file notices and notices for code imported into Wine.

Use `manifest.json` in the assembled runtime for the pinned upstream inputs
and corresponding source locations. The Open Window Wine modifications are
in `runtime/patches/` in this repository. The direct Mac builds of Wine and
its dependencies are dynamically linked.

DXMT's source build links LLVM 15.0.7 statically into its shader converter;
`DXMT-LLVM.txt` preserves its Apache-2.0-with-LLVM-exception notice and
third-party notices. `DXMT-DirectX-headers.txt` and `DXMT-NVAPI.txt` retain
notices from the pinned header submodules. These are build inputs in the
manifest; their archives are pinned alongside DXMT in `sources.lock`.
