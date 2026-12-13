# D3DMetal environment variables and GPTK 3.0 notes

Paths use the aliases in [README](README.md). This document catalogs environment variable names found via a `strings` listing of Apple's `D3DMetal.framework/Versions/A/D3DMetal` (`com.apple.D3DMetal`, version `3.0`, `LSMinimumSystemVersion=14.0`, `DTPlatformVersion=15.4`; CrossOver 26.3 binary SHA-256 `05a7beaed4494a4f5f53d3f626a82fffc3b70146436a908b7048a0632a49e1a8`), verified against the identical `D3DM_*` and `MTL_*` string set in Apple's standalone `Evaluation_environment_for_Windows_games_3.0.dmg`.

In accordance with `ARCHITECTURE.md` §7, no decompilation of D3DMetal was performed. Only variables documented in Apple's public documentation have stated semantics here. All other `D3DM_*` names below are recorded strictly as **names only, semantics unverified** and serve as **Phase 2 performance candidates** (per `PLAN.md`) to test empirically against Metal HUD on a fixed benchmark scene.

## Publicly documented variables

| Variable | Documented behavior | Source |
| --- | --- | --- |
| `D3DM_ENABLE_METALFX` | Defaults to `0` (OFF). On macOS 26 Tahoe, setting `1` (ON) converts DLSS functions to MetalFX where possible; `0` disables DLSS availability. GPTK 3.0's setup notes instruct renaming `nvngx-on-metalfx.{so,dll}` to `nvngx.{so,dll}` for experimental MetalFX integration. Phase 2 performance candidate. | Apple GPTK 3.0 `Read Me.rtf` in `Evaluation_environment_for_Windows_games_3.0.dmg` ("Prepare your environment", "Environment Variables") |
| `D3DM_SUPPORT_DXR` | Defaults to `0` (OFF) on M1/M2 Macs and `1` (ON) on M3 and later Macs. Setting `1` (ON) enables DirectX Raytracing (DXR) support and interfaces in D3DMetal's D3D12 translation layer. Phase 2 performance candidate. | Apple GPTK 3.0 `Read Me.rtf` ("Environment Variables") |
| `D3DM_DXIL_PROCESS_DEBUG_INFORMATION` | Set to `1` alongside `MTL_CAPTURE_ENABLED=1` to process embedded shader debug info (compiled with `-Zi -Qembed_debug` in DXC) when capturing a Metal workload in Xcode. Present in `D3DMetal` 3.0 strings. | Apple GPTK 3.0 `Read Me.rtf` ("Debugging your game with Metal debugger") and [Metal Shader Converter](https://developer.apple.com/metal/shader-converter/) |
| `MTL_HUD_ENABLED` | Set to `1` to enable Apple's Metal Performance HUD overlay (real-time FPS, frame intervals, GPU time, memory and thermal metrics). Used as the Phase 2 measurement overlay. | [Monitoring your Metal app's graphics performance](https://developer.apple.com/documentation/xcode/monitoring-your-metal-apps-graphics-performance) |
| `MTL_SHADER_VALIDATION` | Set to `1` to enable Metal Shader Validation, a runtime diagnostic layer that detects out-of-bounds GPU accesses, null resource bindings and invalid address space casts (diagnostic tool, not a performance knob). | [Validating your app's Metal shader usage](https://developer.apple.com/documentation/xcode/validating-your-apps-metal-shader-usage) |

Apple's GPTK 3.0 `Read Me.rtf` also documents two companion variables outside `D3DMetal`'s `D3DM_*`/`MTL_*` strings:

- `MTL_CAPTURE_ENABLED=1` — enables Xcode Metal GPU Frame Capture alongside `D3DM_DXIL_PROCESS_DEBUG_INFORMATION=1`. See GPTK 3.0 `Read Me.rtf` ("Debugging your game with Metal debugger") and [Capturing a Metal workload in Xcode](https://developer.apple.com/documentation/xcode/capturing-a-metal-workload-in-xcode).
- `ROSETTA_ADVERTISE_AVX` — defaults to `0` (OFF). On macOS 15 Sequoia and later, `1` instructs Rosetta 2 to advertise AVX/AVX2/BMI/F16C capability via `cpuid` without altering which instructions Rosetta can translate. See GPTK 3.0 `Read Me.rtf` ("Environment Variables", "Troubleshooting") and [launch pipeline](launch-pipeline.md).

## Undocumented variables from D3DMetal strings (names only, semantics unverified)

Every name below was observed in `strings` of `D3DMetal.framework/Versions/A/D3DMetal` (3.0) without public Apple documentation. They are **names only, semantics unverified** and tracked as **Phase 2 performance candidates** for controlled measurement:

- `D3DM_ENABLE_ASYNC_COMMIT`
- `D3DM_MULTITHREADED_INTERFACE_ENABLE`
- `D3DM_VENDOR_ID`
- `D3DM_DEVICE_ID`
- `D3DM_DEVICE_DESCRIPTION`
- `D3DM_DEVICE_REVISION`
- `D3DM_DEVICE_SUBSYS`
- `D3DM_LOD_BIAS`
- `D3DM_MIN_LOD_CLAMP`
- `D3DM_NVNGX_PATH`
- `D3DM_SHOW_HUD_STATS`
- `D3DM_EXE_OVERRIDE`
- `D3DM_NO_WINDOW`
- `D3DM_WAIT_ON_RESET`
- `D3DM_ALLOW_HOOKING`
- `D3DM_BOUNDS_CHECK`
- `D3DM_RETAIN_REFERENCES`
- `D3DM_FLUSH_POS_INF_TO_NAN`
- `D3DM_FORCE_RTZ_TEXWRITE`
- `D3DM_POSITION_INVARIANCE`
- `D3DM_SAMPLE_NAN_TO_ZERO`
- `D3DM_IGNORE_D3D11_RENDER_BARRIERS` (also present in the `D3DMetal` 3.0 `strings` listing; `D3DM_NOT_IMPLEMENTED` also appeared in `strings` as a marker/diagnostic string rather than an environment knob)

## Additional GPTK 3.0 Read Me notes

Observations from `Read Me.rtf` and `redist/lib/` inside Apple's `Evaluation_environment_for_Windows_games_3.0.dmg`, plus [Apple Game Porting Toolkit](https://developer.apple.com/games/game-porting-toolkit/):

- **Redistributable layout (`redist/lib/`).** Contains `external/D3DMetal.framework`, `external/libd3dshared.dylib`, `wine/x86_64-windows/{atidxx64,d3d10,d3d11,d3d12,dxgi,nvapi64,nvngx-on-metalfx}.dll`, and symlinks in `wine/x86_64-unix/*.so` pointing to `../../external/libd3dshared.dylib`. Compared to CrossOver 26.3's `R/lib64/apple_gptk/`, Apple's DMG additionally ships `d3d10.{dll,so}` and names the MetalFX shim `nvngx-on-metalfx.{dll,so}` until renamed to `nvngx.{dll,so}`. See [graphics](graphics.md).
- **Shader cache path.** Troubleshooting in `Read Me.rtf` instructs clearing stale shader caches at `$(getconf DARWIN_USER_CACHE_DIR)/d3dm/<GAME_NAME>/shaders.cache`, matching the live capture in [graphics](graphics.md#live-dx11-game-capture-one-armed-cook).
- **Logging.** D3DMetal logs messages prefixed with `D3DM` to the launching Terminal and to the macOS unified log under category `"D3DMetal"`.
- **Platform notes.** `Read Me.rtf` states Apple Silicon and macOS 15 Sequoia or higher (16 GB+ RAM recommended), while the framework `Info.plist` specifies `LSMinimumSystemVersion=14.0` (`DTPlatformVersion=15.4`) and `D3DM_ENABLE_METALFX` specifies macOS 26 Tahoe.
