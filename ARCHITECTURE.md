# Open Window — Architecture Contract

Open Window runs Windows software (primary target: Windows Steam and its games) on
Apple Silicon Macs. Phase 1 reproduces how CrossOver works, using only open-source
components plus user-supplied Apple D3DMetal. Phase 2 tunes for maximum FPS.

This file is the shared contract between all agents working on the project.
Change it only in a dedicated commit that explains why.

## 1. How CrossOver works (summary; details in `docs/teardown/`)

| Layer | CrossOver 26.3 | Open Window equivalent |
|---|---|---|
| Win32 → POSIX | CodeWeavers Wine fork (LGPL, `crossover-sources-*.tar.gz`), x86_64 build, runs under Rosetta 2, new-WoW64 (32-bit PE runs inside 64-bit host process) | Same source tree, built by `runtime/` scripts |
| Launcher | Perl `bin/wine` script composes env (`WINEPREFIX`, `WINEDLLPATH`, `WINELOADER`, `WINESERVER`, `WINEMSYNC`, `ROSETTA_ADVERTISE_AVX=1`, `DOTNET_EnableWriteXorExecute=0`, GStreamer paths, `CX_APPLEGPTK_LIBD3DSHARED_PATH`) then execs `wineloader` | `OpenWindowKit.WineEnvironment` (Swift), same variables, explicit env (never inherit `DYLD_*`) |
| Prefix ("bottle") | `~/Library/Application Support/CrossOver/Bottles/<name>`, `cxbottle.conf`, template `win10_64` | `~/Library/Application Support/OpenWindow/Bottles/<name>`, `bottle.json` |
| D3D9/10/11 | DXMT (→Metal), DXVK (→Vulkan→MoltenVK→Metal), wined3d (→OpenGL) | Same, open source |
| D3D11/12 | Apple D3DMetal (`lib64/apple_gptk`) | Optional; imported by the user from Apple's Game Porting Toolkit download, never redistributed by us |
| Per-app fixes | Obfuscated compat DB read by `cxcompatdb.so` inside Wine (per-exe graphics backend, env vars, nvngx redirect) | Our own open `compat/compatdb.json`, applied by the Swift launcher |
| App recipes | Signed "CrossTie" XML (`crossover.tie`) | Our own Swift install recipes (Steam first) |

## 2. Product shape

* `Open Window.app` — SwiftUI app. Library of installed Steam games, "Open Steam",
  per-game settings (graphics backend, HUD, AVX, msync, resolution scaling), logs.
* `ow` — CLI over the same `OpenWindowKit` library (headless testing / automation).
* `OpenWindowKit` — Swift package: runtime discovery, bottles, process launch,
  Steam install + library parsing, compat DB, cleanup/uninstall.
* `runtime/` — scripts that build the Wine runtime + graphics layers reproducibly.

Target: macOS 14+, Apple Silicon (Rosetta 2 required). Intel Macs: best-effort.

## 3. File-system footprint (clutter budget)

Everything the product writes lives in exactly these places. Nothing else, ever,
apart from the macOS-managed Metal caches in the last row.

| Path | Contents | Removed by uninstall |
|---|---|---|
| `/Applications/Open Window.app` | App + CLI + **embedded runtime** at `Contents/Resources/runtime/` (like CrossOver's `SharedSupport/CrossOver`) | user drags to Trash |
| `~/Library/Application Support/OpenWindow/` | `Bottles/`, `Components/d3dmetal/` (user-imported), `compat/` overrides, `settings.json` | yes (`ow uninstall --all`) |
| `~/Library/Caches/OpenWindow/` | downloads (SteamSetup.exe etc.), per-bottle DXMT and DXVK caches in `shaders/<bottle>/{dxmt,dxvk}` | yes |
| `~/Library/Logs/OpenWindow/` | rotated logs (size-capped), DXVK logs in `<bottle>/dxvk` | yes |
| `$(getconf DARWIN_USER_CACHE_DIR)` (macOS-managed, exception) | Metal shader caches no launcher variable can redirect: `d3dm/<exe>/` (D3DMetal), `dxmt/<exe>/com.apple.metal/` (DXMT 0.81), and `dev.openwindow.OpenWindow.wineloader/` (Metal's default cache for the runtime's Wine loader) | only `dev.openwindow.OpenWindow.wineloader/`. The `d3dm/<exe>` and `dxmt/<exe>` entries are keyed by executable name and can be shared with CrossOver, so Open Window never deletes them |

Forbidden: `~/.wine`, `/usr/local`, `/opt`, `~/Applications/Wine*`, `~/.local`,
`~/.config`, LaunchAgents/Daemons, privileged helpers, kexts, login items, system-wide
env changes, file-type associations, Dock/menu entries created by `winemenubuilder`.

Dev builds: all build trees and toolchains under `<repo>/.build/` (gitignored).
If a build tool must come from Homebrew, record it in `runtime/BUILD_DEPS.md`.

## 4. Runtime layout (embedded in the app, also `.build/dist/runtime/` in dev)

```
runtime/
  manifest.json                 # component versions, source URLs, sha256 of inputs
  bin/wine  bin/wineserver      # x86_64 Mach-O (run under Rosetta)
  lib/wine/x86_64-unix/         # *.so unix side
  lib/wine/x86_64-windows/      # 64-bit PE builtins
  lib/wine/i386-windows/        # 32-bit PE builtins (WoW64)
  lib/                          # x86_64 dylibs: freetype, gnutls…, libMoltenVK.dylib
  lib/graphics/dxmt/{x86_64-windows,i386-windows,x86_64-unix}/
  lib/graphics/dxvk/{x86_64-windows,i386-windows}/
  share/wine/                   # wine.inf, fonts, nls
```

D3DMetal (if imported): `~/Library/Application Support/OpenWindow/Components/d3dmetal/<version>/`
mirroring CrossOver's `lib64/apple_gptk/{external,wine}` layout.

Dev override: `OW_RUNTIME=/abs/path/to/runtime` makes `OpenWindowKit` use that runtime.

## 5. Launch contract

`OpenWindowKit` launches every Windows process with an explicit environment, built from:
1. a minimal base (`HOME`, `USER`, `LANG`, `TMPDIR`, `PATH=<runtime>/bin:/usr/bin:/bin`),
2. runtime vars (`WINEPREFIX`, `WINEDLLPATH`, `WINELOADER`, `WINESERVER`, `WINEDEBUG=-all` unless logging),
3. bottle settings (`WINEMSYNC=1`, `ROSETTA_ADVERTISE_AVX=1`, `DOTNET_EnableWriteXorExecute=0`,
   `WINEDLLOVERRIDES` incl. `winemenubuilder.exe=d`, graphics backend selection),
4. compat DB entry for the target exe,
5. per-game user overrides (highest priority).

Graphics backend selection is a launcher concern: choose DLL search order / overrides so the
selected backend's `d3d*.dll`/`dxgi.dll` win. Exact mechanism is decided by the runtime work
(see `docs/teardown/graphics.md`) and must not require copying DLLs into `system32`.

## 6. Safety rules

* No root, no `sudo`, no privileged helper, no SIP/Gatekeeper changes.
* Downloads: HTTPS only, pinned SHA-256 (or Authenticode/vendor signature check for Steam's installer, whose hash changes), stored in Caches.
* Bottles do **not** map `Z:` → `/` by default. Shell folders (Documents, Desktop…) are real
  directories inside the bottle, not symlinks into `~`. Opt-in "share folder" maps one chosen dir.
* `winemenubuilder` disabled → no `.desktop`/`.app` shims or file associations.
* Every spawned process is tracked; quitting a bottle runs `wineserver -k` and waits.
* Quarantine attributes are removed only from files we built or verified.
* Logs never contain Steam credentials; `WINEDEBUG` traces are opt-in.

## 7. Licensing rules

* CrossOver's proprietary parts (GUI, Perl scripts, compat DB, CrossTie recipes) are studied
  only as observable behaviour and plain-text configuration. Never copy their code or data into
  this repo, never decompile the GUI, never decode the obfuscated compat DB.
* Free-software parts (Wine fork, DXVK, DXMT, MoltenVK, GStreamer…) may be analysed and reused
  under their licenses; keep license texts in `runtime/licenses/` and the runtime `manifest.json`.
* D3DMetal is Apple-licensed: never commit or bundle it; import from the user's own GPTK download.

## 8. Repository layout

```
ARCHITECTURE.md  PLAN.md
docs/teardown/        # CrossOver deconstruction (teardown agent)
runtime/              # build scripts, patches, BUILD_DEPS.md, licenses/ (runtime agent)
Package.swift         # OpenWindowKit, ow CLI, OpenWindow app target (app agent)
Sources/OpenWindowKit/  Sources/ow/  Sources/OpenWindowApp/
Tests/OpenWindowKitTests/
scripts/              # bundle/sign/uninstall helpers
.build/               # gitignored: all build output and toolchains
```
