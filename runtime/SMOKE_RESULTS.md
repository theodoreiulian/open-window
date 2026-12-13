# Smoke results

Run on 2026-12-09 on an Apple M1 Max with macOS 27.0.1 (26A434) and Xcode
27.2. The runtime was built from scratch by `runtime/build-wine.sh` and
assembled with `runtime/assemble.sh` in the `ow-steep` worktree:
CodeWeavers Wine 26.3.0 with the five `runtime/patches/wine-*.patch` (including
`wine-icu.patch` and `wine-syscall-narrow-args.patch`), PE modules shipped
without DWARF, DXMT 0.81, DXVK-macOS 1.10.3, MoltenVK 1.4.2, and D3DMetal
3.0 imported from Apple's "Evaluation environment for Windows games 3.0"
image. The build took 17 min, assembly 40 s and the smoke test 127 s.

```sh
runtime/build-wine.sh && runtime/assemble.sh
OW_D3DMETAL_VERSION=3.0 runtime/smoke-test.sh
```

All 37 steps passed and the script exited 0. A later run on 2026-12-09 with the app-ID
hook (Phase 2A) passed all 41 steps, including the four `steam-appid` steps. The Phase 2B runs
(2026-12-10, `OW_D3DMETAL_VERSION=3.0`) passed all 43 steps, with the `steam-appid` children
checking the merged env through `GetEnvironmentVariableW`. No step is still failing. Each
step has a 120 s limit (`OW_SMOKE_TIMEOUT`). Logs are in
`.build/test-prefixes/smoke.*/results/`.

| Test | Result | Wall time | Checks |
| --- | --- | --- | --- |
| `links` | PASS | 2.68 s | `relocate-macho.py`: 44 thin x86_64 Mach-O files, install names, `LC_RPATH` and dependencies inside the runtime or the OS, and no build path in any of 1808 files |
| `version` | PASS | 0.73 s | `wine --version` |
| `wineboot` | PASS | 16.76 s | Prefix creation, then no `Z:` drive and real (unlinked) profile folders |
| `cmd-ver` | PASS | 0.60 s | `cmd /c ver` |
| `console-x86_64` | PASS | 0.07 s | 64-bit console program |
| `syscall-narrow-args-x86_64` | PASS | 0.07 s | `NtQueryDirectoryObject(\??)` with dirty upper bytes in `restart` and `single_entry` ends after 17 entries, and `GetLogicalDrives` returns C: |
| `user-name-default-x86_64` | PASS | 0.28 s | Without `OW_WINDOWS_USER`: `GetUserNameW/A` = `crossover`, `%USERPROFILE%` and `CSIDL_PROFILE` = `C:\users\crossover` |
| `console-i686` | PASS | 0.38 s | 32-bit (WoW64) console program |
| `syscall-narrow-args-i686` | PASS | 0.39 s | Same as x86_64 through the WoW64 thunks |
| `user-name-default-i686` | PASS | 0.65 s | Same as x86_64, 32-bit |
| `vulkan` | PASS | 41.35 s | Vulkan instance and physical device through winevulkan and MoltenVK |
| `dxmt-x86_64` | PASS | 10.08 s | DXMT's `d3d11.dll` is loaded (PE size and timestamp) and creates a hardware device |
| `dxvk-d3d11-x86_64` | PASS | 1.49 s | DXVK-macOS `d3d11.dll` is loaded and creates a hardware device |
| `wined3d-d3d9-x86_64` | PASS | 2.15 s | Wine's `d3d9.dll` creates a HAL device |
| `dxmt-i686` | PASS | 0.92 s | DXMT, 32-bit |
| `dxvk-d3d11-i686` | PASS | 0.93 s | DXVK-macOS, 32-bit |
| `wined3d-d3d9-i686` | PASS | 2.63 s | WineD3D D3D9, 32-bit |
| `dxvk-d3d9-wined3d` | PASS | 3.04 s | With DXVK selected, D3D9 stays on Wine's `d3d9.dll` |
| `d3dmetal-x86_64` | PASS | 0.50 s | D3DMetal's `d3d11.dll` is loaded and creates a hardware device |
| `d3dmetal-i386-fallback` | PASS | 0.76 s | Explicit D3DMetal in a 32-bit process falls back to DXMT |
| `auto-x86_64-d3dmetal` | PASS | 0.46 s | `auto` selects D3DMetal when imported |
| `auto-i686-dxmt` | PASS | 0.77 s | `auto` selects DXMT for 32-bit |
| `auto-x86_64-no-d3dmetal` | PASS | 0.50 s | `auto` selects DXMT without an import |
| `missing-d3dmetal-fallback` | PASS | 0.46 s | A missing D3DMetal root falls back to DXMT |
| `missing-dxmt-fallback` | PASS | 4.39 s | A runtime copy without DXMT falls back to WineD3D |
| `child-backend` | PASS | 0.56 s | A child started with `CreateProcess` is resolved again: parent `wined3d`, child `dxmt` from the compat rule |
| `append-arguments-x86_64` | PASS | 0.34 s | `appendArguments` gives `"first original" --ow-one "--ow two"`: appended in order, `--ow-one` not repeated, the spaced argument quoted |
| `append-arguments-i686` | PASS | 0.61 s | Same through the WoW64 32-bit process parameters |
| `steam-appid-x86_64` | PASS | 0.18 s | A parent sets `SteamAppId=123` in its Windows environment only, as Steam does, and starts a child. The hook reads the ID from the child's Windows environment and layers three rules: the app-ID rule's `dxmt` beats the exe rule's `wined3d`, `env SMOKE_TIER=both` comes from the exe+app rule, `SMOKE_APP` and `SMOKE_EXE` both apply, and `dll smokeprobe=n` is passed to `add_load_order_override`. The child (`tests/envprobe.c`) reads its Windows environment the way PE modules do: `SMOKE_TIER=both` replaces the `Smoke_Tier=inherited` it inherited (one entry, case-insensitive), and `SMOKE_APP=1` and `SMOKE_EXE=1` are present |
| `steam-appid-none-x86_64` | PASS | 0.13 s | The same child without `SteamAppId`: only the exe rule applies (`wined3d`, `SMOKE_TIER=exe` in the Windows environment too), no app-ID rule matches, and `SMOKE_APP` is absent |
| `steam-appid-i686` | PASS | 0.45 s | Same as x86_64 for a 32-bit (WoW64) child, whose 32-bit environment copy is rebuilt too |
| `steam-appid-none-i686` | PASS | 0.50 s | Same, 32-bit |
| `icu-enabled-x86_64` | PASS | 0.39 s | With a compat rule setting `OPENWINDOW_ICU=1`, `icu.dll` loads through `LoadLibraryExW(..., LOAD_LIBRARY_SEARCH_SYSTEM32)` and replays the MSVC `std::chrono` calls: tzdata 2026f, 638 zones, 175 links (`US/Eastern` to `America/New_York`), current zone Europe/Paris, and exact offsets, transitions and abbreviations for Paris (winter GMT+1, summer GMT+2), New York (EST) and UTC |
| `icu-disabled-x86_64` | PASS | 0.07 s | Without the rule `LoadLibraryExW` fails with error 1114, so programs see no `icu.dll` |
| `icu-enabled-i686` | PASS | 0.40 s | Same as x86_64 through WoW64 |
| `icu-disabled-i686` | PASS | 0.40 s | Same as x86_64, 32-bit |
| `pe-no-dwarf` | PASS | 19.17 s | No `lib/wine/{i386,x86_64}-windows/*.dll` has a `.debug_` section |
| `malformed-compat` | PASS | 0.67 s | Truncated compat JSON falls back to WineD3D |
| `prefix-graphics` | PASS | 0.01 s | No D3D, DXGI or `winemetal` DLL in `system32`/`syswow64` changed during the graphics tests |
| `user-name-env-x86_64` | PASS | 0.34 s | In a new session with `OW_WINDOWS_USER=user`: `GetUserNameW/A` = `user`, profile `C:\users\user` exists |
| `user-name-env-i686` | PASS | 0.65 s | Same, 32-bit |

The `vulkan` step took 41.0 to 41.5 s in every fresh-prefix run on this Mac,
but 5.7 to 9.8 s when rerun in an existing prefix with the same environment.
The cause was not identified. The probe's own output appears only at the end.

The graphics probes create a device but do not present. A separate run on
the final runtime (not part of `smoke-test.sh`, because it opens visible
windows) created a 256x256 swap chain and called `Present` 10 times. Every
combination returned `S_OK`:

| Backend | x86_64 D3D11 | i686 D3D11 | x86_64 D3D9 | i686 D3D9 |
| --- | --- | --- | --- | --- |
| DXMT | PASS | PASS | not applicable | not applicable |
| DXVK-macOS (Wine `dxgi.dll`) | PASS | PASS | not applicable | not applicable |
| WineD3D | PASS | PASS | PASS | PASS |
| D3DMetal | PASS | not applicable (falls back) | not applicable | not applicable |

The `syscall-narrow-args` probe also ran against a runtime built without
`wine-syscall-narrow-args.patch`. On x86_64 it failed with "restarted:
entry 2, context 1 after 1", which confirms it detects the bug. i386 passed
either way. `GetLogicalDrives` alone returned C: on that runtime, because
stale upper bytes depend on the caller's earlier register use.

## Footprint

**Shipped files.** Assembly runs `relocate-macho.py --rewrite`, and the
`links` step validates the result. All 44 Mach-O files under
`.build/dist/runtime` are thin x86_64. Their install names are `@rpath/...`
or absent, their `LC_RPATH` entries are `@loader_path`-relative inside the
runtime, and their dependencies resolve inside the runtime or to
`/System/Library` and `/usr/lib`. None mentions `/opt/homebrew`,
`/usr/local` or the build tree.

A byte search of all 1808 files (`grep -a`) finds no `/opt/homebrew`, no
`.build/`, no repository path and no `com.codeweavers`. Before this work,
1578 files embedded the build machine's absolute paths, which the earlier
`otool`-only check missed. Three strings remain, none of them a dependency:

* `bin/wineserver`: Wine's fallback `/usr/local/share/wine/nls`, read only
  if the runtime's own `share/wine/nls` lacks a file.
* `lib/wine/x86_64-unix/crypt32.so`: `/usr/local/share/certs/` in Wine's
  Unix certificate list, scanned only if the macOS keychain gives no roots.
* `lib/graphics/dxmt/x86_64-unix/winemetal.so`: `/Users/runner/work/dxmt/...`
  LLVM header paths from DXMT's upstream CI build of the release binary.

**Host writes during the smoke run** (measured in the 2026-12-08 run and not
repeated on 2026-12-09). Marker files were touched before and
after the run, and every file modified between them was listed in: all of `$HOME`
(`~/Library` included), `DARWIN_USER_CACHE_DIR`, `DARWIN_USER_TEMP_DIR`,
`/tmp`, `/var/tmp` and `/Users/Shared`. `fs_usage` needs root, so it was not
used. Concurrent writes by other apps (Chrome, Spotlight, the other agent's
Steam bottle) were attributed by path and excluded. The smoke test wrote
nothing to `$HOME`, `~/Library`, `/tmp`, `/var/tmp`, `/Users/Shared` or
`DARWIN_USER_TEMP_DIR`. Wineserver state stays in `<prefix>/.wineserver`,
and the DXMT shader database stays in the run's cache directory.

The only writes outside `.build/` were Metal shader caches under
`DARWIN_USER_CACHE_DIR`, which macOS owns. These are the known exceptions:

| Path under `DARWIN_USER_CACHE_DIR` | Writer |
| --- | --- |
| `d3dm/d3d-x86_64.exe/shaders.cache/` | D3DMetal (expected exception) |
| `dxmt/<exe>/com.apple.metal/` for `d3d-x86_64.exe`, `d3d-i686.exe`, `selected-child.exe` | DXMT 0.81's `dxgi.dll`, which hard-codes this Metal pipeline cache path |
| `dev.openwindow.OpenWindow.wineloader/` (`com.apple.metal`, `com.apple.metalfe`, `com.apple.gpuarchiver`) | Metal's default cache for the Wine loader's bundle identifier (WineD3D, MoltenVK) |

Before `wine-loader-identity.patch`, the loader identified itself as
`com.codeweavers.CrossOver.wineloader` ("CrossOver-Hosted Application").
The first smoke run of this session therefore wrote Metal caches into
CrossOver's own `DARWIN_USER_CACHE_DIR/com.codeweavers.CrossOver.wineloader`
directory. The final run wrote nothing there.

## Known gaps

* The D3D probes check module selection and device creation. Presentation is
  covered only by the manual run above.
* Without `OW_WINDOWS_USER` the Windows profile stays `C:\users\crossover`,
  which keeps existing bottles working. OpenWindowKit must set
  `OW_WINDOWS_USER` from `bottle.json` for new bottles.
* DXMT's `nvapi64.dll` and `nvngx.dll` ship but load only with DXMT selected
  and `DXMT_ENABLE_NVEXT=1`. Neither smoke-tests a DLSS path.
* The upstream DXVK 3.2.1 and `dxvk-macos-d3d9` candidates were dropped
  before this run, and their logs are not retained. The current DXVK 1.10.3
  log shows MoltenVK 1.4.2 reporting `geometryShader` and
  `shaderCullDistance` as `0`, consistent with the reasons in
  [BACKENDS.md](BACKENDS.md).

## Source-built DXMT and Steep MSAA regression (2026-12-12)

Coordinator base: `5e7e3db`. `OW_D3DMETAL_VERSION=3.0 runtime/smoke-test.sh`
passed **47/47** checks: the original 43 and four new MSAA regressions.
Results: `<repo>/.build/test-prefixes/smoke.E2qFtVdD/results/summary.txt`;
console: `<repo>/.build/logs/smoke-dxmt-final.log`.

DXMT is built from v0.81 source commit
`ca4f7fb1865e8b5bf4e09026ed1763898b2e6709`, with
`runtime/patches/dxmt-steep-msaa.patch`. The manifest records the commit,
source digest, patch digest, pinned submodules and build tools. Both Windows
architectures retain the release DLL layout, and winemetal.so is x86_64.
Assembly verified 44 Mach-O binaries and checked 1,810 files for embedded
build paths. No Homebrew dylib is shipped. Swift tests: **74 passed**.

| Additional check | x86_64 | i686 |
|---|---|---|
| Generic executable: 1/2/4 accepted, unsupported 8/16/32 rejected | PASS | PASS |
| `steep.exe`: 1/2/4 unchanged, 8/16/32 fall back to Metal support | PASS | PASS |

Each probe checks both quality-level APIs and `CheckFeatureSupport` format
flags, clears each accepted texture, resolves it and verifies every readback
pixel, under `MTL_DEBUG_LAYER=1`. Counts 0 and 33 fail in both profiles. After review,
only counts above 1 enter the texture fallback resolver. Upstream's earlier
dimension validation already rejects count 0, and both quality queries return
zero levels for it; the original single-sample branch is preserved.
The Steep probe logs `sample count 8 clamped to 4` on this M1 Max.

Build footprint incident: an exploratory Apple `xcodebuild -downloadComponent
metalToolchain -exportPath ...` invocation created a 2,215-byte system-owned
asset catalog under `/System/Library/AssetsV2/com_apple_MobileAsset_MetalToolchain/`
before being stopped. No toolchain was installed globally. The final script
avoids that exporter: it fetches the pinned public Apple asset directly and
unpacks all toolchain files under `<repo>/.build/`. An initially misplaced
local download directory was moved under `<repo>/.build/`; no build directory
remains beside the worktrees. Apple's unprivileged `xcodebuild -deleteComponent metalToolchain -buildVersion
27B47` reported removal of the canceled asset, but the system catalog remains.
No elevated-privilege cleanup was attempted.

The final build normalizes DXMT PE timestamps to zero and fixes build dates to
the pinned commit. Re-linking d3d10core.dll and applying Wine's builtin marking
again yielded the same SHA-256. These flags affect build metadata, not MSAA
behavior; the final runtime also passed all 47 checks.

The MSAA probe was then strengthened to compile vertex/pixel shaders, clear to
black, draw a fullscreen triangle, resolve and verify the drawn color. All
four targeted probes passed again (generic/Steep, x86_64/i686), including the
Steep profile's 8/16/32 requests. This additionally checks airconv shader
translation and pipeline sample counts, without requiring an unlocked screen.
Logs: `<repo>/.build/dxmt-research/msaa-draw-{generic,steep}-{x86_64,i686}.log`.
The runtime binaries did not change for this test enhancement.


### Review follow-up: preserve the original single-sample branch

The texture fallback now calls `ResolveSampleCount` only when `SampleCount > 1`.
The original branch for counts of 1 or less is unchanged. Upstream already rejects
count 0 in the earlier dimension-validation check, so the public creation API
still returns `E_INVALIDARG` for it, with zero quality levels in both profiles.
The first review smoke run passed the original 43 checks but failed the four MSAA
probes because the probe incorrectly expected zero-count creation to succeed.
That expectation was corrected; the runtime binaries were unchanged between those
smoke runs.

DXMT was rebuilt for both Windows architectures and reassembled. Architecture/load
paths passed for 44 Mach-O binaries, and build-path checks passed for 1,810 files.
The manifest records patch SHA-256
`3ae6fd6a7b1847a07a445f2e479b642e378eb941cc3dbed6b285415c5f6e3a5f`.
The final `OW_D3DMETAL_VERSION=3.0 runtime/smoke-test.sh` passed **47/47**,
including shader draw, resolve and readback in all four MSAA cases.
Results: `<repo>/.build/test-prefixes/smoke.gW2aYNsn/results/summary.txt`;
console: `<repo>/.build/logs/smoke-dxmt-review-final.log`.
Steam remained on the original app-bundle runtime throughout this follow-up;
no real-bottle overrides or sleep assertions were added.
