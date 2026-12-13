# CrossOver 26.3 on Apple Silicon

CrossOver runs Windows PE code inside Wine's x86-64 macOS processes. Rosetta translates the host process, and Wine's WoW64 layer lets the same 64-bit Unix runtime host i386 Windows code. Wine supplies the Windows API, process and registry model. Graphics DLLs selected at process startup provide the rendering implementation, and Wine's Mac driver connects Windows windows and input to AppKit. [Launch pipeline](launch-pipeline.md) · [Graphics](graphics.md) · [macOS integration](macos-integration.md)

```mermaid
flowchart TD
    GUI["CrossOver UI / wine or cxstart"] --> W["wineloader (x86-64) → ntdll.so → winewrapper.exe"]
    W --> P["Windows PE process (x86-64 or i386 via WoW64)"]
    P <-->|"Windows objects and process state"| S["wineserver · optional MSync"]
    P --> M["winemac.so → AppKit / Quartz"]
    P --> B["Wine builtin DLL search · per-process backend"]
    B --> D["DXMT / D3DMetal → Metal"]
    B --> V["DXVK → winevulkan / MoltenVK → Metal"]
    B --> G["wined3d → Vulkan or OpenGL"]
    P --> R["macOS translates the x86-64 host with Rosetta"]
```

The diagram follows the installed launcher and published Wine source. CodeWeavers documents Auto as a per-game lookup with WineD3D as the default in the absence of a match. The published fork tries Vulkan before OpenGL in its automatic WineD3D adapter path. [Graphics](graphics.md) · [CrossOver graphics settings](https://support.codeweavers.com/en_US/miscellanous/advanced-settings-in-crossover-mac-26)

| CrossOver component | License or provenance | How Open Window replaces it |
| --- | --- | --- |
| GUI, Perl launchers, Wine wrapper and bottle scripts | CrossOver license §§2–3 and project §7. The wrapper's source was absent from the archive and its license was unverified | SwiftUI and Swift CLI. Start the open Wine loader directly and implement only required orchestration |
| Wine, wineserver, WoW64, winemac and MSync | LGPL 2.1, installed `license.txt` Appendix A and `S/wine/COPYING.LIB` | Build CodeWeavers' published Wine source, including its macOS patches |
| DXMT and DXVK | MIT and zlib respectively, installed `license.txt` Appendix A | Build both as Wine builtins and keep them in runtime backend directories |
| MoltenVK and GStreamer | Apache 2.0 and LGPL 2.1 respectively, installed `license.txt` Appendix A and `S/moltenvk/LICENSE` | Ship matching x86-64 libraries and plugins |
| D3DMetal and libd3dshared | Apple license, `R/lib64/apple_gptk/external/D3DMetal.framework/Resources/LICENSE` | Optional user import from Apple's Game Porting Toolkit |
| Compat library and signed database | CrossOver proprietary, project §7 and `cxcompatdb.so` string at file offset `0xd270` | Open rules in JSON and an open Wine startup selector |
| Bottle configuration and Steam CrossTie | CrossOver proprietary, project §7 | `bottle.json`, isolated prefixes and an independently written Steam recipe |
| Rosetta | Apple-provided macOS translation | Use the host's Rosetta installation for the x86-64 runtime |

## Evidence

- `A` is `/Applications/CrossOver.app/Contents`, `R` is `A/SharedSupport/CrossOver`, and `U` is `~/Library/Application Support/CrossOver`. The installed `A/Info.plist` reports `26.3`, build `26.3.0.39832`. Static inspection was on arm64 macOS 27.0.1 (26A434).
- `S` is the extracted `sources/` directory in `.build/teardown/src/`. The archive identifies Wine 11.0, DXVK v1.10.3, MoltenVK 1.2.10 and GStreamer 1.24.4 in `S/wine/VERSION`, `S/dxvk/meson.build:1`, `S/moltenvk/MoltenVK/MoltenVK/API/mvk_private_api.h:65–67` and `S/gstreamer/meson.build:2`. Source line numbers refer to the archive with SHA-256 `ac99c8ca4b3848f3e81784135f023df266b61c2345726ea55a50b3e030dd6872`. [CodeWeavers 26.3.0 sources](https://media.codeweavers.com/pub/crossover/source/crossover-sources-26.3.0.tar.gz)
- REA 7.0.0 ran via `npx -y rea-agents@latest … --json` using an ephemeral Node 24.22.1 and npm cache in `.build/teardown/`. `inspect-macho` and `inspect-pe-imports` were used on free-software binaries. The GUI and private compat library evidence comes from metadata or string listings. [REA CLI reference](https://github.com/morluto/rea/blob/main/docs/getting-started/cli.md) See [bottles](bottles.md), [Steam](steam.md), [compat database](compat-db.md) and [D3DMetal knobs](d3dmetal-knobs.md) for the corresponding source and config evidence.
