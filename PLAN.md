# Open Window — Plan

## Phase 1 — Works, solid, safe (CrossOver parity for Steam)

| Track | Owner | Branch / worktree | Deliverable |
|---|---|---|---|
| A. Teardown | Codex | `ow-teardown` | `docs/teardown/*.md`: launch pipeline, bottle template, graphics backend wiring, msync, D3DMetal wiring, Steam recipe + fixes, black-box observations |
| B. Runtime | Codex | `ow-runtime` | `runtime/` scripts that build Wine (CodeWeavers LGPL source) + DXMT + DXVK + MoltenVK into `.build/dist/runtime/`, smoke tests |
| C. App + Kit | Antigravity | `ow-app` | `OpenWindowKit`, `ow` CLI, SwiftUI app, bundling script, unit tests |
| D. Integration | Claude (coordinator) | this branch | merge A–C, end-to-end: create bottle → install Steam → launch a game |

Exit criteria for Phase 1:
1. `ow bottle create steam` + `ow steam install` + `ow steam launch` work on a clean Mac.
2. Steam logs in, downloads and launches a DX9, a DX11 and a DX12 game (DX12 needs D3DMetal).
3. Footprint check: only the paths in ARCHITECTURE.md §3 are touched (`scripts/footprint-check.sh`).
4. `ow uninstall --all` leaves nothing behind.

**Status (2026-12-09): complete.** See docs/E2E_RUN_2.md (clean bottle) and docs/E2E_RUN_3.md (final
signed app on a real Steam bottle). DX11 verified: One-armed cook (~99 FPS) and Steep (~81 FPS), both
on D3DMetal 3.0. DX9/DX12 titles still to be exercised. Root-caused along the way:
docs/STEAM_BLACK_WINDOW.md (CEF out-of-process compositor; Win64/SysV narrow-argument ABI) and
docs/STEEP.md (icu.dll for Ubisoft Connect; DWARF in PE modules).

## Phase 2 — Performance (highest FPS)

- **2A — foundations:** per-game overrides keyed by Steam app ID reach games (owcompat reads SteamAppId),
  `ow game set`, `ow bench` harness with avg/1%-low/frame-time percentiles, baselines in docs/PERF_BASELINE.md.
- **2B — experiments:** one variable at a time against the baseline, winners recorded per game in compatdb.json.
- **2C — defaults:** promote wins that hold across games to bottle defaults; document trade-offs.

**Status (2026-12-13): 2A and 2B complete; 2C closed with the defaults unchanged.** Details in
docs/PERF_EXPERIMENTS.md.
- No setting beat the defaults for Steep: thread QoS, D3DMetal async commit and multithreaded
  interface, display capture, Retina, AVX off, MSync off (−5.6 %). Steep is GPU-bound in the world.
- DXMT is now built from source (`runtime/build-dxmt.sh`) with `runtime/patches/dxmt-steep-msaa.patch`
  (upstream 3Shain/dxmt#244), so Steep runs on it. Title screen: +5.8 % over D3DMetal 3.0, but 73 %
  more CPU and a worse 0.1 % low. Steep stays on D3DMetal (the user's decision,
  2026-12-13); DXMT is opt-in (`ow game set steam 460920 backend dxmt`).
- MetalFX (DXMT spatial swapchain) works at 1.5x and 2x as a sharpness option, at 2–4 % FPS cost.
- Bugs fixed on the way: rule env now reaches PE modules; MSync is bottle-wide, and bundled rules no
  longer pin MSync or AVX; bench survives launcher hangs and the lock screen.
- Bottle defaults stay as they were (auto backend → D3DMetal for 64-bit D3D11, MSync on, AVX on,
  Retina off). One game each way is too little evidence to move `auto` to DXMT, even though DXMT was
  40 % faster on One-armed cook.

Final build (2026-12-13): `.build/app/Open Window.app` (432 MB) with the source-built DXMT. Runtime
smoke 47/47, Swift tests 74/74, footprint check PASS, Steam starts, logs in and renders from it.

**Open leads**, by expected value for the user's main game (Steep):
1. A lower Steep render size with MetalFX upscaling (changes the user's game settings, so it's the user's call).
2. macOS Game Mode through a per-game `.app` loader (Wine processes have no bundle ID today).
3. Exercise a DX9 and a DX12 title (Phase 1 exit criterion still open).
