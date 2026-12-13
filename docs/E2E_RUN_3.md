# End-to-end run 3: final runtime, the user's bottle, Steep

Run on 2026-12-09 on an Apple M1 Max with macOS 27.0.1, from the worktree at
`<workspaces>/ow-steep`, at commit `a3ec45d` (the coordinator tip after the
Steep fixes). Unlike runs 1 and 2, this run switched the user's real `steam`
bottle onto the final app, as the coordinator asked.

## Pipeline

The build inputs (`cache`, `work`, `deps`, `deps-build`, `tools`,
`bison-build`) were APFS clones of `<workspaces>/ow-runtime/.build`, so the
ow-runtime worktree was not touched. Its `wine-build` was not cloned: the patch
fingerprint changed, so `build-wine.sh` starts from the tarball anyway.

| Step | Result | Time |
| --- | --- | --- |
| `runtime/build-wine.sh` | Dependencies, then Wine from the CodeWeavers tarball with all five patches, including `wine-icu.patch` and `wine-syscall-narrow-args.patch` | 17 min |
| `runtime/assemble.sh` | `.build/dist/runtime`, with the PE modules stripped of DWARF (`lib/wine/{i386,x86_64}-windows` 170 MB and 171 MB; 429 MB in all) | 40 s |
| `OW_D3DMETAL_VERSION=3.0 runtime/smoke-test.sh` | All 37 steps pass, including `icu-enabled`/`icu-disabled` on both architectures and `pe-no-dwarf`. Details in [runtime/SMOKE_RESULTS.md](../runtime/SMOKE_RESULTS.md) | 127 s |
| `scripts/bundle-app.sh` | `.build/app/Open Window.app`, 437 MB | 39 s |
| `codesign --verify --deep --strict --verbose=2` | "valid on disk" and "satisfies its Designated Requirement" | under 1 s |

The bundled `Contents/MacOS/ow runtime info`, with `OW_RUNTIME` unset, reports
`Source: appBundle`, version 26.3.0, rooted in the app's
`Contents/Resources/runtime`.

Final app: `<workspaces>/ow-steep/.build/app/Open Window.app`.

## The user's `steam` bottle

Every command below used the bundled `Contents/MacOS/ow` with `OW_RUNTIME`
unset. The user had quit Steam and Ubisoft Connect beforehand.

1. **Per-game Metal HUD for Steep.** `ow bottle set` has no per-game key, so
   `bottle.json` got `perGame["Steep.exe"] = {"metalHUD": true}` next to the
   existing `OAC-Win64-Shipping.exe` entry, with a copy of the previous file
   kept in `.build/steep/`. `ow bottle info steam` lists both overrides.
2. **`ow steam launch`.** The runtime's `wine.inf` is newer than the bottle's,
   so Wine updated the prefix on first start. Afterwards `.update-timestamp`
   equals the new `wine.inf` time. The `icu.dll` copies in `system32` and
   `syswow64` are byte-identical to the build's, and `kernelbase.dll` there has
   no `.debug_` sections. The bottle's `compat/merged/steam.json` carries the
   `upc.exe` rule (`OPENWINDOW_ICU=1`) and the `Steep.exe` per-game entry.
3. **Steam logs in by itself.** The window appeared 30 s after launch. It
   shows the Store with the account menu, signed in from the remembered
   session with no prompt (`.build/steep/e2e3/steam.png`).

## Steep (460920)

`ow steam run 460920` at 14:11:48.

| Time | Event |
| --- | --- |
| 14:11:49 | Steam starts `steep.exe -uplay_steam_mode` (D3DMetal, per `+owcompat`) |
| 14:11:53 | `UbisoftGameLauncher.exe` starts, then `upc.exe` (i386, DXMT). `upc.exe` loads `icu.dll` and keeps running. No `UplayCrashReporter` |
| 14:12:21 | Ubisoft Connect starts the game instance of `Steep.exe` (D3DMetal) |
| 14:12:45 | Steep's window turns fullscreen, 1512x982 pt |
| 14:13:45 | Screenshot in gameplay: skier on the slope, the activity card, "Change Sport", "Binoculars", "Time of day" (`.build/steep/e2e3/steep-1.png`) |

The Metal HUD in that screenshot reads: M1 Max, macOS 27.0, x86_64, D3D11,
1512x982, "Composited", 80.65 FPS, GPU 9.45 ms, frame interval 12.40 ms,
Metal 2.71 GB, app 4.50 GB, "Game Porting Toolkit 3.0" (D3DMetal).

The Wine log of the whole session has no unhandled exception and no
`dbghelp_dwarf` line. Before the DWARF strip, run 6 of
[STEEP.md](STEEP.md) logged 1650 such lines and then crashed.

**Closing.** `ow run steam -- taskkill /im Steep.exe` closed the game.
Steam's `gameprocess_log.txt` records, at 14:14:00, the game instance and
`UbisoftGameLauncher.exe` exiting with code 0, and the `-uplay_steam_mode`
stub with 42. The stub returns 42 whenever it hands the game to Ubisoft
Connect, so 42 alone did not mean the earlier failure; `UbisoftGameLauncher`
exiting with 1 did. `upc.exe` and its CEF helpers stay in the background after
the game, as on Windows. `taskkill /f` ended them so that no Ubisoft process
was left.

## One-armed cook (1977530)

The game had been uninstalled on 2026-12-08 at 22:45, before this run, so the
first `ow steam run 1977530` failed in Steam with `AppError_18`. The user
reinstalled it from Steam (build 15137192), and the run was repeated.

`ow steam run 1977530` at 14:21:02. `+owcompat` resolved `OAC.exe` and
`OAC-Win64-Shipping.exe` (both x86_64) to D3DMetal. The game window was
fullscreen, 1512x982 pt, within 6 s. The capture at 14:22 shows the main
menu: the kitchen scene, "Play", "Inventory", "Catering", and "Start game"
(`.build/steep/e2e3/oac-window.png`, local only because it shows account
and friend names). The bottle's existing per-game override for
`OAC-Win64-Shipping.exe` turned on the Metal HUD: D3D11, x86_64, 1512x982,
99.19 FPS, GPU 6.74 ms, frame interval 10.08 ms, Metal 1.10 GB, app 1.41 GB,
"Game Porting Toolkit 3.0".

`ow run steam -- taskkill /im OAC-Win64-Shipping.exe` closed the game. At
14:22:27 Steam recorded `OAC.exe`, the shipping executable and
`steamerrorreporter64.exe` exiting with code 0.

## Final state

No game, Ubisoft Connect process or crash reporter is running. Steam keeps
running in the `steam` bottle, started by the bundled app's `ow` on the
final runtime. `bottle.json` keeps the new `Steep.exe` Metal HUD override.

## Problems found

| Problem | Status |
| --- | --- |
| Per-game overrides keyed by a Steam app ID (what `GameSettingsSheet` writes, `"460920"` or `"steam:460920"`) become compat entries matching only `steamAppID`. The runtime hook matches `exeName` only, so these overrides never reach a game Steam starts. Keys that are executable names (`Steep.exe`, `OAC-Win64-Shipping.exe`) work | Open. The hook could read Steam's `SteamAppId` environment variable, or the app could write executable-name keys |
| `ow bottle set` cannot set per-game overrides, so this run edited `bottle.json` | Open |
