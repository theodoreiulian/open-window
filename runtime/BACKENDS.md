# Per-process graphics backend contract

Launch `R/bin/wine` where `R` is the absolute runtime path. Use the same
base environment for direct Wine processes and for the process running Steam.

| Variable | Value |
| --- | --- |
| `WINEPREFIX` | Absolute bottle path |
| `WINELOADER` | `R/bin/wine` |
| `WINESERVER` | `R/bin/wineserver` |
| `WINEDLLPATH` | `R/lib/wine` |
| `WINEDLLOVERRIDES` | Include `winemenubuilder.exe=d` and any app DLL overrides |
| `WINEMSYNC` | `1` or `0`, consistent across the bottle and its wineserver |
| `ROSETTA_ADVERTISE_AVX` | `1` when enabled, otherwise absent |
| `DOTNET_EnableWriteXorExecute` | `0` |
| `OW_GRAPHICS_BACKEND` | Bottle default, one of `auto`, `wined3d`, `dxmt`, `dxvk`, `d3dmetal` |
| `OW_COMPATDB` | Absolute path to the bottle's merged compatibility JSON (`~/Library/Application Support/OpenWindow/compat/merged/<bottle>.json`), when available |
| `OW_D3DMETAL_ROOT` | Absolute path to a user-imported D3DMetal version directory, when available |
| `OW_WINDOWS_USER` | The bottle's Windows user name from `bottle.json` (`windowsUser`): 1 to 20 characters from `A-Z`, `a-z`, `0-9`, `.`, `_` and `-`, not only periods. It sets `GetUserName`, `USERNAME` and the profile `C:\users\<name>`. When unset or invalid the name is `crossover`, which existing bottles use. Keep it constant for a bottle: another value starts a new, empty profile directory |
| `DXMT_SHADER_CACHE_PATH` | `~/Library/Caches/OpenWindow/shaders/<bottle>/dxmt` (absolute) for DXMT's `shaders_<n>.db`. A relative or missing value makes DXMT use `DARWIN_USER_CACHE_DIR/dxmt/<exe>/` |
| `DXVK_STATE_CACHE_PATH` | `~/Library/Caches/OpenWindow/shaders/<bottle>/dxvk` (absolute). Without it, DXVK 1.10 writes `<exe>.dxvk-cache` next to the game |
| `DXVK_LOG_PATH` | `~/Library/Logs/OpenWindow/<bottle>/dxvk` (absolute), or `none`. Without it, DXVK writes `<exe>_d3d11.log` into the working directory. OpenWindowKit creates these three directories before every launch |

During prefix initialization and maintenance, set `OW_GRAPHICS_BACKEND=wined3d`
and leave `OW_COMPATDB` unset. Keep the launcher environment explicit. The
resolver only runs when at least one of `OW_GRAPHICS_BACKEND`, `OW_COMPATDB`
or `OW_D3DMETAL_ROOT` is set; with none of them, every process uses WineD3D.
An unrecognised backend name counts as `auto`. The resolver sets
`CX_ACTIVE_GRAPHICS_BACKEND` and `CX_APPLEGPTK_LIBD3DSHARED_PATH` internally.
The launcher can use `WINEDEBUG=+owcompat,+loaddll` to trace selection and
DLL loading.

## Compatibility rules

The resolver reads OpenWindowKit's version 1 database format. An entry
matches a process through `match.exeName` (the process basename, ignoring
case), `match.steamAppID`, or both, in which case both must match. Every
matching entry applies its backend, native environment variables, DLL
overrides and appended arguments. `avx` and `arguments` are for the Swift
launcher, which uses them only for processes it starts itself. `msync` and
`retina` are bottle-wide, and the launcher ignores them in entries: MSync is
a mode of the bottle's wineserver that every process must share (a client
with `WINEMSYNC=1` exits when the server started without it), and winemac
reads Retina mode from the bottle's registry. The bundled database pins
neither `msync` nor `avx`, because Steam's environment reaches every game it
starts.

**Steam app ID.** Steam puts `SteamAppId` and `SteamGameId` into the
Windows environment of a game it starts, and the game's children inherit
them. Wine starts a child with its parent's Unix environment, so the
resolver reads the ID from the process's own Windows environment block
(`ProcessParameters->Environment`), not with `getenv`. `SteamAppId` wins.
`SteamGameId` counts only when it is a plain app ID of at most 31 bits,
because shortcuts and mods use 64-bit game IDs. Every process of a Steam
game therefore matches the game's `steamAppID` entries, including
launchers, crash reporters and, for Ubisoft games, Ubisoft Connect started
from the game.

**Precedence.** Matching entries are layered in three tiers, lowest first:
`exeName` only, then `steamAppID` only, then both. Within a tier an earlier
entry wins, because OpenWindowKit writes the runtime file highest priority
first (per-game overrides, then the user database, then the bundled one).
`graphicsBackend` comes from the highest-precedence entry that names a
backend other than `auto`. `env` and `dllOverrides` merge key by key, the
higher precedence winning. `appendArguments` accumulate from the lowest
precedence up, and an argument already present is not repeated.
`WINEDEBUG=+owcompat` traces the app ID, each matching entry with its tier,
the final environment values, DLL overrides and the backend.

**DLL overrides.** Each `dllOverrides` entry (`"d3d11": "n,b"`; `n`, `b`,
`n,b`, `b,n`, or `d` to disable) is passed to the CodeWeavers loader's
`add_load_order_override`, at the same level as `WINEDLLOVERRIDES`, for
this process only.

**Frame log.** When the merged `env` sets `OPENWINDOW_FRAME_LOG` to an
absolute directory, the resolver replaces `-[CAMetalLayer nextDrawable]` in
that process. Each call appends a line to
`<dir>/frames-<Unix pid>.log`: `CLOCK_UPTIME_RAW` nanoseconds and the layer
address, after a `# openwindow frame log 1` header line. D3DMetal, DXMT and
MoltenVK (DXVK) take one drawable per presented frame, so consecutive
timestamps of the busiest layer are the frame times. The cost is one
`write(2)` of about 30 bytes per frame. `ow bench` sets this variable
through a temporary per-game override. WineD3D presents through OpenGL and
is not covered.

```json
{
  "schemaVersion": 1,
  "entries": [
    {
      "id": "example-game",
      "match": { "exeName": "example.exe" },
      "graphicsBackend": "dxmt",
      "env": { "DXMT_LOG_LEVEL": "info" }
    },
    {
      "id": "steam-webhelper",
      "match": { "exeName": "steamwebhelper.exe" },
      "appendArguments": ["--no-sandbox", "--in-process-gpu", "--disable-gpu"]
    }
  ]
}
```

`appendArguments` is an array of strings. The resolver appends them to the
Windows command line (`PEB->ProcessParameters->CommandLine`, and for an i386
WoW64 process also the 32-bit copy that `GetCommandLineW` reads). It runs
before any PE code in the process, so it also reaches processes that another
Windows program starts, such as the `steamwebhelper.exe` instances Steam
creates. Arguments go after all of the original arguments, in array order,
each preceded by one space. An argument that is already present in the line
as a whole token, delimited by whitespace, a double quote or the line's
ends, is not repeated, and the remaining arguments keep their order. There
is no shell parsing or variable expansion. An argument containing a space
or tab is wrapped in double quotes. The resolver skips empty strings,
non-strings, arguments containing a double quote or NUL, and quoted
arguments ending in a backslash. If the resulting line would exceed 32767
UTF-16 code units (Windows' limit, including the terminator, and counting
three extra units per argument), the command line stays unchanged.
`WINEDEBUG=+owcompat` traces the final line.

A missing, invalid or oversized database uses the bottle default. The
resolver reads up to 256 KiB from a regular file. It applies string-valued
`env` entries before graphics DLLs load, in both environments of the
process. `setenv` serves Unix-side readers (D3DMetal's `D3DM_*`, the
resolver's own `OPENWINDOW_*`). PE modules read the Windows environment
block with `GetEnvironmentVariableW` (DXMT's and DXVK's `d3d11.dll` and
`dxgi.dll` read `DXMT_*` and `DXVK_*` that way, and `icu.dll` reads
`OPENWINDOW_ICU`). Wine builds that block from the parent's block before
the resolver runs, so the resolver rebuilds it in a new allocation with
the rule's variables replacing any of the same name (compared
case-insensitively, as Windows does). A WoW64 process gets its 32-bit
copy rebuilt too, below 2 GiB. Before this, a per-game `DXMT_*` variable
never reached a game Steam started (found in Phase 2B with
`DXMT_LOG_PATH`). `WINEDEBUG=+owcompat` traces `windows environment: N
variables`. Loader, resolver and filesystem variables such as
`WINEMSYNC`, `OW_*`, `DYLD_*`, `WINE*`, `CX_*`, `HOME` and `TMPDIR` come
from the launcher or the resolver. Descendants inherit both
environments, and the rules themselves are resolved again for each
child, including games started through Steam's `CreateProcess`.

## Resolution order

1. Determine the requested backend: use the matching executable's explicit
   `graphicsBackend` from `OW_COMPATDB` when present (and not `auto`),
   otherwise use `OW_GRAPHICS_BACKEND` (`auto` when unset or unrecognised).
2. Resolve through the CrossOver-compatible fallback chain, advancing to the
   next entry whenever the candidate's files are missing or ineligible for the
   process architecture or host OS:
   - `auto` → `d3dmetal` (when imported at `OW_D3DMETAL_ROOT` and the process
     is `x86_64`) → `dxmt` (when macOS 15+ and files exist) → `wined3d`.
   - Explicit `d3dmetal` on an `i386` (WoW64) process or with missing files →
     `dxmt` → `wined3d`.
   - Explicit `dxmt` with missing files or on macOS < 15 → `wined3d`.
   - Explicit `dxvk` with missing files → `d3dmetal` → `dxmt` → `wined3d`.
   - Explicit `wined3d` → `wined3d`.

| Backend | Search root | Eligibility |
| --- | --- | --- |
| WineD3D | `R/lib/wine` | Built into Wine |
| DXMT | `R/lib/graphics/dxmt` | macOS 15+, `x86_64-unix/winemetal.so`, and `d3d11.dll`, `dxgi.dll` and `winemetal.dll` for the process architecture |
| DXVK | `R/lib/graphics/dxvk` | `d3d11.dll` (or a `d3d9.dll`, which is not shipped) for the process architecture |
| D3DMetal | `G/wine` | x86_64 process and an imported x86_64 component rooted at `G` (`external/libd3dshared.dylib`, `external/D3DMetal.framework/D3DMetal`, `wine/x86_64-windows/{d3d11,dxgi}.dll`, `wine/x86_64-unix/d3d11.so`) |

A selected root is searched before Wine's own modules, so any DLL it does
not contain comes from Wine. The runtime ships exactly these backend files,
which `manifest.json` also lists under `graphicsBackends`:

| Root | `x86_64-windows` | `i386-windows` | `x86_64-unix` |
| --- | --- | --- | --- |
| `lib/graphics/dxmt` (DXMT 0.81) | `d3d10core`, `d3d11`, `dxgi`, `winemetal`, `nvapi64`, `nvngx` | `d3d10core`, `d3d11`, `dxgi`, `winemetal` | `winemetal.so` |
| `lib/graphics/dxvk` (DXVK-macOS 1.10.3) | `d3d10core`, `d3d11` | `d3d10core`, `d3d11` | none |

DXMT 0.81 is built from pinned source by `runtime/build-dxmt.sh` (see
[BUILD_DEPS.md](BUILD_DEPS.md)). The runtime manifest records its full source
commit and `dxmt-steep-msaa.patch` hash. That local patch enables an MSAA
fallback for `steep.exe`: an unsupported count uses the highest supported
lower count reported by Metal, while supported counts are unchanged. Both
multisample quality queries use the same resolver; format-support feature
flags are unchanged. Other executable profiles retain upstream behavior.
This is a compatibility workaround, not full emulation of 8-sample shaders.

DXMT's swapchain spatial upscaler is enabled with
`DXMT_METALFX_SPATIAL_SWAPCHAIN=1`; use
`DXMT_CONFIG=d3d11.metalSpatialUpscaleFactor=1.5;` (or `2.0`) to set its
output scale. In v0.81 it keeps the game's backbuffer size and multiplies
the Metal output dimensions; it does not lower the game's render resolution.

The WineD3D modules are Wine's builtin `d3d8`, `d3d9`, `d3d10`, `d3d10_1`,
`d3d10core`, `d3d11`, `dxgi` and `wined3d` for both architectures. With DXVK
selected, D3D10/11 devices come from DXVK while `dxgi.dll` and `d3d9.dll`
stay WineD3D's. DXVK 1.10.3 creates its own Vulkan device for Wine's DXGI
adapter, and swap chains created through Wine's `dxgi.dll` present. DXMT's
`nvapi64.dll` and `nvngx.dll` resolve only while DXMT is selected, and
`nvngx.dll` initialises only with `DXMT_ENABLE_NVEXT=1`.

DXMT handles D3D10/11. Open Window ships `DXVK-macOS 1.10.3` (`Gcenx/DXVK-macOS`,
`d3d10core.dll` and `d3d11.dll`) for D3D10/11 and WineD3D (built into Wine) for
D3D9. Upstream DXVK 3.2.1 was dropped because MoltenVK 1.4.2 lacks Vulkan's
required `geometryShader` feature (`Skipping: Device does not support required
feature 'geometryShader'`). `dxvk-macos-d3d9` (`alexhohn/DXVK-macOS`) was also
evaluated and dropped because its `d3d9.dll` unconditionally requests
`geometryShader` and `shaderCullDistance`, which stock Khronos MoltenVK 1.4.2
rejects with `VK_ERROR_FEATURE_NOT_PRESENT` (unlike CodeWeavers' forked
MoltenVK). DXVK 1.10.3 logs both features as `0` on MoltenVK 1.4.2. See
[SMOKE_RESULTS.md](SMOKE_RESULTS.md) for the backend and fallback results.

## Wine hook and D3DMetal bridge

Open Window compiles its MIT-licensed `runtime/owcompat/owcompat.c` as
`R/lib/wine/x86_64-unix/cxcompatdb.so`. Wine's published loader already opens
this filename beside `ntdll.so` before process initialization completes.
The constructor queries `NtQueryInformationProcess` for the process image
name and WoW64 status, then calls Wine's exported `prepend_dll_path` for a
selected backend. Wine's builtin loader maps PE files marked as builtins and
looks for paired Unix libraries in the backend root. Because Wine only searches
`WINEDLLDIR*` for a builtin DLL outside prefix bootstrap when a file already
exists in the Windows system directory, `share/wine/wine.inf` installs
1032-byte `winemetal.dll` placeholder DLLs in `system32` and `syswow64` so
DXMT resolves `winemetal.dll` / `winemetal.so` without copying backend DLLs
into the prefix. Native app DLLs retain Wine's normal override handling. The
prefix retains its original DLLs.

The CodeWeavers x86_64 Darwin build already enables the D3DMetal bridge.
It opens the imported `G/external/libd3dshared.dylib` on macOS 14+ for
registering non-native code regions. Each imported PE module has a sibling
module symlink in `G/wine/x86_64-unix` pointing to the same dylib for its
Unix-call table. Keep `G/external/D3DMetal.framework` beside the dylib.
Open Window uses the absolute import path and needs no `DYLD_*` settings.
The Apple 3.0 import includes `d3d10.dll` and `nvngx-on-metalfx.dll`.
The importer preserves the latter and adds a local `nvngx.dll` alias.

The Apple 3.0 image's `License.rtf` §§2A(iii) and 2C describe a
non-commercial redistribution grant. Section 2C specifically covers
separate distribution of the complete framework or components from
`redist`. The importer retains the supplied license and framework notices.
Open Window distributes D3DMetal through user import.

## ICU time zones (`icu.dll`)

Windows 10 1903 and later ship the ICU C API as `System32\icu.dll`. The MSVC
C++ library loads it with `LoadLibraryExW(L"icu.dll", NULL,
LOAD_LIBRARY_SEARCH_SYSTEM32)` for `std::chrono::get_tzdb()`, `current_zone()`
and `zoned_time`, and throws `std::system_error` when it is missing. Wine has no
`icu.dll`. `runtime/patches/wine-icu.patch` adds `dlls/icu`: a PE module for
i386 and x86_64 that exports the 14 functions the library resolves
(`ucal_close`, `ucal_get`, `ucal_getCanonicalTimeZoneID`,
`ucal_getDefaultTimeZone`, `ucal_getTZDataVersion`,
`ucal_getTimeZoneDisplayName`, `ucal_getTimeZoneTransitionDate`,
`ucal_inDaylightTime`, `ucal_open`, `ucal_openTimeZoneIDEnumeration`,
`ucal_setMillis`, `uenum_close`, `uenum_count`, `uenum_unext`), and a Unix
side, `icu.so`, that calls the same functions in macOS's
`/usr/lib/libicucore.A.dylib`. One parameter layout serves both
architectures, so WoW64 needs no thunks.

The module is opt-in per process. It loads only when the process's native
environment has `OPENWINDOW_ICU=1`, which a compatibility rule sets through
`env`. Elsewhere `DllMain` fails (`ERROR_DLL_INIT_FAILED`) and programs see no
`icu.dll`, as before. A partial ICU must stay invisible to programs that
expect all of it: .NET 5 and later, for example, probe the same file and abort
when a required symbol is missing. The bundled database enables it for
`upc.exe` (Ubisoft Connect); see `docs/STEEP.md`.

`wineboot` copies the module into `system32` and `syswow64`, and the loader
needs that copy because of the `SEARCH_SYSTEM32` flag. New bottles get it at
creation. Existing bottles get it at the prefix update Wine runs when the
runtime's `share/wine/wine.inf` changes, which every runtime assembly does.

## Shipped PE modules carry no DWARF

`runtime/assemble.sh` runs `llvm-strip --strip-debug` on every PE module in
`lib/wine/{i386,x86_64}-windows`, as CrossOver ships its own. The Wine build
tree keeps the DWARF for debugging. When a program initialises symbol handling
(`SymInitialize` with `fInvadeProcess`, as Steep does at startup), Wine's
`dbghelp` parses the DWARF of every loaded module. With our clang-built
modules that cost Steep 2 s and then crashed `dbghelp` with an integer division
by zero on a `DW_OP_div` location expression (`dwarf.c`, `compute_location`).
Stripping also shrinks the PE modules from 954 MB to 341 MB. The smoke test's
`pe-no-dwarf` check fails if a shipped DLL still has `.debug_` sections.

## Process identity and host files

The runtime puts wineserver state in `<prefix>/.wineserver` and initializes
a prefix with local Windows shell folders and no host drive mappings.
Stop a bottle with the same `WINEPREFIX` and `WINESERVER`, running
`wineserver -k` followed by `wineserver -w`.

`runtime/patches/wine-loader-identity.patch` replaces the CodeWeavers loader
identity. The Info.plist embedded in `R/lib/wine/x86_64-unix/wine` has
`CFBundleIdentifier` `dev.openwindow.OpenWindow.wineloader` (also its ad-hoc
signing identifier, recorded as `loaderBundleIdentifier` in `manifest.json`)
and the default `CFBundleName` `Open Window Hosted Application`. As in
CrossOver, the loader renames the application menu after each Windows
executable. Metal keys its default caches by this identifier, so Wine
processes no longer share CrossOver's caches or preferences domain.

Metal-based backends write shader caches under the per-user
`DARWIN_USER_CACHE_DIR` (`getconf DARWIN_USER_CACHE_DIR`). macOS owns this
directory, and no launcher variable redirects all of these caches:

| Writer | Path under `DARWIN_USER_CACHE_DIR` | Control |
| --- | --- | --- |
| D3DMetal | `d3dm/<exe>/shaders.cache/` | None |
| DXMT 0.81 `dxgi.dll` (Metal pipeline cache) | `dxmt/<exe>/com.apple.metal/` | `DXMT_USE_DEFAULT_METAL_CACHE=1` switches to the Metal default below |
| DXMT shader database | `dxmt/<exe>/shaders_<n>.db` | Moved by an absolute `DXMT_SHADER_CACHE_PATH` |
| Metal default (WineD3D through OpenGL, MoltenVK) | `dev.openwindow.OpenWindow.wineloader/` (`com.apple.metal`, `com.apple.metalfe`, `com.apple.gpuarchiver`) | None |

The `d3dm/<exe>` and `dxmt/<exe>` entries are keyed only by executable name,
so CrossOver running the same executable shares them. Only the
`dev.openwindow.OpenWindow.wineloader` directory belongs unambiguously to
Open Window, and `ow uninstall` removes only that one. Launch with an absolute `DXMT_SHADER_CACHE_PATH` so the DXMT
shader database stays under `~/Library/Caches/OpenWindow/`.
