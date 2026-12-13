# Performance experiments (Phase 2B)

One variable at a time against the Phase 2A defaults ([PERF_BASELINE.md](PERF_BASELINE.md)).
The screening scenes run without input: Steep's title screen and One-armed cook's main menu.
One-armed cook is a control only. A change that helps both is a candidate for every game. One
that helps only Steep becomes a Steep rule. The user does not play One-armed cook, so it gets
no per-game rules. A variant counts as a win when its mean beats the default by more than twice
the run-to-run standard deviation.

Machine: MacBook Pro M1 Max (MacBookPro18,4), macOS 27.0.1, built-in 3024x1964 120 Hz panel,
Low Power Mode off. Power: AC, except Steep's block 1 rounds 1 and 2 (battery, 2026-12-09
22:35 to 23:41 per `pmset -g log`); see block 1 below. Runtime and app built from this branch. Frame times come from the runtime hook's
`CAMetalLayer nextDrawable` log ([PERF_BASELINE.md](PERF_BASELINE.md)). Every variant runs
through `ow bench`, which writes the variant as a temporary per-game override keyed by the Steam
app ID and restores it after each run. Runs of different variants are interleaved
(`--interleave`), so slow drift does not favour one variant. Steep: 60 s warm-up, 45 s sampled.
One-armed cook: 20 s warm-up, 40 s sampled. CPU % is the presenting process's CPU time over the
sampled window (100 % = one core).

### Results

Block 1 ran on 2026-12-09 between 22:53 and 00:03, with the screen unlocked. Steep's third
round hit a launcher hang (see Method notes) and ran on 2026-12-11 at 23:38 to 23:47, on AC
(rounds 1 and 2 were on battery). Its default run (143.4) is within 1.5 FPS of rounds 1 and 2,
and each round is interleaved, so the rounds are merged. Both games are presented "Composited" in
every block 1 run (Metal HUD in the screenshots).

**Steep, title screen (block 1)**

| Variant | Runs (FPS) | Mean | sd | Δ vs default | 1% low | 0.1% low | p99 ms | CPU % | Verdict |
|---|---|---|---|---|---|---|---|---|---|
| default (D3DMetal 3.0) | 144.9 / 145.7 / 143.4 | 144.7 | 1.2 | — | 79.2 | 58.0 | 11.45 | 302 | baseline |
| `OPENWINDOW_THREAD_QOS=user-interactive` | 144.2 / 144.5 / 141.6 | 143.4 | 1.6 | −1.2 (−0.8 %) | 78.0 | 62.4 | 11.86 | 302 | no change |
| `D3DM_ENABLE_ASYNC_COMMIT=1` | 144.4 / 144.1 / 139.4 | 142.7 | 2.8 | −2.0 (−1.4 %) | 79.5 | 69.1 | 11.97 | 302 | no change |
| `D3DM_MULTITHREADED_INTERFACE_ENABLE=1` | 144.7 / 143.9 / 144.1 | 144.2 | 0.4 | −0.4 (−0.3 %) | 80.8 | 67.8 | 11.53 | 304 | no change |
| backend `dxmt` (DXMT 0.81) | — | — | — | — | — | — | — | — | does not run: stalls at the splash screen |

**One-armed cook, main menu (block 1, control)**

| Variant | Runs (FPS) | Mean | sd | Δ vs default | 1% low | 0.1% low | p99 ms | CPU % | Verdict |
|---|---|---|---|---|---|---|---|---|---|
| default (D3DMetal 3.0) | 101.4 / 102.7 / 101.8 | 102.0 | 0.6 | — | 70.9 | 46.4 | 12.49 | 181 | baseline |
| `OPENWINDOW_THREAD_QOS=user-interactive` | 102.0 / 102.4 / 102.3 | 102.2 | 0.2 | +0.2 (+0.2 %) | 71.5 | 54.3 | 12.48 | 181 | no change |
| `D3DM_ENABLE_ASYNC_COMMIT=1` | 101.9 / 102.0 / 102.1 | 102.0 | 0.1 | 0.0 | 71.8 | 51.6 | 12.54 | 181 | no change |
| `D3DM_MULTITHREADED_INTERFACE_ENABLE=1` | 102.4 / 102.0 / 110.1 | 104.8 | 4.6 | +2.9 (+2.8 %) | 75.2 | 46.3 | 11.74 | 181 | no change (one outlier run) |
| backend `dxmt` (DXMT 0.81) | 140.0 / 143.2 / 143.4 | 142.2 | 1.9 | +40.2 (+39.5 %) | 77.0 | 34.5 | 9.29 | 261 | win |

A win needs the mean to beat the default by more than twice the larger run-to-run sd of the
two. Block 2 (presentation) is in section 3, block 3 (Rosetta AVX, MSync) in sections 4 to 6.

**Where Steep's time goes.** On the title screen the Metal HUD shows 5.74 ms of GPU time in a
6.87 ms frame (145.6 FPS). In world, PERF_BASELINE recorded about 12 ms of GPU time in a 14 ms
frame. Steep is mostly GPU-bound on this Mac. Its CPU use (about 3 cores) is spread over many
threads, none above 28 % of a core. One-armed cook is the opposite: 6.15 ms of GPU time in a
10.65 ms frame on D3DMetal, so it is bound by the CPU side, which is where DXMT wins.

### Method notes

- **Lock screen.** The Mac locked itself at about 00:03 (no user input since 23:41). From then
  on Steep's Metal HUD reported "Direct" instead of "Composited", and every variant ran at
  exactly 120.0 FPS, the panel's refresh rate (1 % low 103 instead of 83, p99 9.4 ms instead of
  11.4). Those runs (block "1b") are not comparable with the others and are not used.
  `ow bench` now waits while the screen is locked and discards a run if the screen locks during
  the measurement (`CGSessionCopyCurrentDictionary`, `CGSSessionScreenIsLocked`).
- **Ubisoft Connect launch hang.** At 23:17:56 a Steep launch stopped inside Ubisoft Connect
  (its log ends at "Starting game session."), leaving `UbisoftGameLauncher.exe` running. Steam
  tracks that launcher for the app, kept Steep on its running list, and ignored every later
  launch, so five runs failed after 300 s each. `ow bench` closed the processes Steam tracked
  politely and stopped as soon as the install folder was empty, but the launcher has no window
  and ignores a polite close. Now a quit is complete only when Steam logs `Remove <appid> from
  running list` (it escalates to a forced close before that), and a run that finds the app still
  listed closes what Steam tracked before launching (`SteamGameProcessLog.isListedAsRunning`,
  unit-tested with the log lines of this incident). Steep's launch timeout is now 120 s.
- **Per-game env and PE modules.** Checking why DXMT fails, `DXMT_LOG_PATH` set as a per-game
  env had no effect. The runtime hook applied rule env with `setenv`, which only Unix-side
  readers see (D3DMetal's `D3DM_*`, `OPENWINDOW_*`). DXMT's and DXVK's PE DLLs read the Windows
  environment block, which Wine builds from the parent's block before the hook runs. The hook
  now rebuilds that block with the rule's variables (both blocks of a WoW64 process). Smoke
  steps `steam-appid-*` check it through `GetEnvironmentVariableW`. The D3DMetal knobs above were
  measured before the fix. D3DMetal reads them on the Unix side, so they did take effect.
- **Focus.** A game that Steam starts does not become the frontmost app: during the 2026-12-11
  runs the frontmost app stayed the one the user had left in front (`lsappinfo front`). Steep
  and One-armed cook keep presenting at full rate without focus, and every variant runs the
  same way, so the comparisons hold.

## 1. Scheduling and QoS

**What the threads get today.** Steam starts a game as a plain process. A pthread does not
inherit its creator's QoS class (checked natively: after the main thread switched to
user-interactive, new threads still ran at the default priority of 31). Wine's wineserver
already maps Windows thread priorities to Mach policies on macOS (`server/thread.c`,
`apply_thread_priority`): latency and throughput QoS tiers, precedence importance, and the
time-constraint policy for real-time priorities. `NORMAL` maps to tier 1, roughly "legacy". It
never sets a thread's QoS *class*, which is what macOS uses for P-core or E-core placement. The
threads of a Wine process therefore run at the default class: base priority 31, or 26 where
wineserver lowers the importance. `taskinfo` and `powermetrics` need root, so core placement
itself was not observed. `ow bench` now records the presenting process's busiest threads with
their Mach priority and CPU share (`proc_pidinfo`).

**Knob.** The runtime hook now reads `OPENWINDOW_THREAD_QOS` (`user-interactive`,
`user-initiated`, `default`, `utility`) from the merged env, so it can be set per game or by
`ow bench` variants. It sets the main thread's class and installs libpthread's introspection
hook, so every thread started later sets the class as it starts. The threads Wine created
before the library loaded get `pthread_override_qos_class_start_np`. Verified on `ping.exe` in
a test prefix: thread priorities went from `31 26 31 31 31 26` to `37 26 37 37 37 26`. macOS
caps user-interactive at the user-initiated priority (37) outside a foreground app's main
thread, and the threads at 26 are the ones wineserver lowers. Smoke test `thread-qos`.

**Result: no change, and none possible for Steep.** The bench records the presenting process's
eight busiest threads with their Mach priority. In Steep's default configuration they already
run at priority 37 and 49: the game raises its thread priorities and wineserver maps them to
Mach importance. That is above what a QoS class can give a non-main thread outside a foreground
app (37). With the knob, the busiest threads kept the same priorities and the frame rate did not
move (−0.8 % over three runs, within noise). One-armed cook's busiest threads run at 31 to 37, and the knob made
no difference there either (+0.2 %). Not adopted.

## 2. macOS Game Mode

Game Mode never engaged for our games. GamePolicyAgent decides from LaunchServices data, and
LaunchServices registers every Wine process as a bare executable: `lsappinfo` shows
`bundleID=[ NULL ]` for Steam and the games. The loader's Info.plist is embedded in the Mach-O
(`__TEXT,__info_plist`). Metal uses that identity for its caches, but LaunchServices ignores
it. CrossOver's loaders (`lib/wine/x86_64-unix/wine` and `CrossOver-Hosted
Application/wineloader`, read-only) declare no games category either.

A prototype (a runtime clone, no rebuild) moved the loader into `Open Window Game.app` with
`LSApplicationCategoryType=public.app-category.games` and `LSSupportsGameMode`, and left
`x86_64-unix/wine` as a symlink to it. Wine still ran: the loader finds `ntdll.so` through a
symlink inside the bundle. LaunchServices then reported the bundle path, but still no bundle
ID, because it records the path the process was exec'd with, which is the symlink. Wine execs
child processes from `<ntdll dir>/wine` (`dlls/ntdll/unix/loader.c`, `init_paths`). The
CodeWeavers tree already has a mechanism that execs the loader through a per-executable hard
link in the user's temp directory (CW HACK 22144), but our runtime keeps it off
(`OW_ENABLE_LOADER_LINKS`) to keep the footprint clean.

To make Game Mode work, Wine would have to exec games from inside a real `.app`: a per-game
bundle with a hard link to the loader, a games-category Info.plist and an `ntdll.so` link,
under `~/Library/Caches/OpenWindow`, built on CW HACK 22144. This is a runtime patch of a few
hours. Game Mode's effect (scheduling priority over background work, lower Bluetooth latency)
should be small on an otherwise idle Mac running a game on 3 to 4 of its 8 P-cores. It is
deferred until the measurable variants below are done, and recorded as the next candidate.

## 3. Presentation

The Metal HUD reports "Composited" for both games. The windows are 1512x982 points and the
games render at 1512x982 pixels, because Retina mode is off, while the panel is 3024x1964.
WindowServer has to scale every frame, which rules out direct presentation.

**Bug found: Retina mode was never applied.** `WineEnvironment.build` computed the bottle's and
the per-game `retina` value and discarded it (`_ = ... ?? bottle.retina`). winemac reads only
`HKCU\Software\Wine\Mac Driver\RetinaMode`, from the bottle's registry, with no per-application
value. Now `BottleManager.applyRetinaMode` writes it with `reg add`: from `ow bottle set …
retina`, when the app's Bottles view changes the toggle, and before Steam starts (which also
fixes existing bottles). `ow game set … retina` explains that a per-game value has no effect.

Experiments: Retina on (bottle registry, read when a process starts), then Retina on plus
`CaptureDisplaysForFullscreen=y` for `Steep.exe` (winemac's per-app `AppDefaults` key, which
captures the display for fullscreen windows).

Block 2 ran on 2026-12-11 and 12 between 23:47 and 00:25, on AC, with the screen unlocked. It
had three rounds, and each round ran every variant once, next to a default run. Mean FPS alone
can rank a Direct variant below a Composited one that looks worse: on a 120 Hz panel frames
above 120 FPS are never shown, and under the lock screen Steep was "Direct" and paced at 120
with better 1 % lows and p99. Block 2 is therefore judged on the 1 % low and p99 as well.

**Steep, title screen (block 2)**

| Variant | Runs (FPS) | Mean | sd | Δ vs default | 1% low | 0.1% low | p99 ms | CPU % | HUD | Verdict |
|---|---|---|---|---|---|---|---|---|---|---|
| default | 143.5 / 142.2 / 144.2 | 143.3 | 1.0 | — | 78.0 | 63.7 | 11.68 | 300 | Composited | baseline |
| display capture (`CaptureDisplaysForFullscreen=y`) | 139.2 / 139.5 / 140.6 | 139.8 | 0.7 | −3.5 (−2.5 %) | 73.1 | 63.6 | 12.67 | 297 | Composited | loss |
| Retina on | 143.7 / 137.5 / 144.9 | 142.0 | 4.0 | −1.3 (−0.9 %) | 75.3 | 55.6 | 11.85 | 305 | — (see below) | no change, window broken |
| Retina on + display capture | 141.0 / 141.4 / 145.2 | 142.5 | 2.3 | −0.8 (−0.5 %) | 73.7 | 54.3 | 12.17 | 302 | — (see below) | no change, window broken |

**One-armed cook, main menu (block 2, control)**

| Variant | Runs (FPS) | Mean | sd | Δ vs default | 1% low | 0.1% low | p99 ms | CPU % | HUD | Verdict |
|---|---|---|---|---|---|---|---|---|---|---|
| default | 103.4 / 103.4 / 104.9 | 103.9 | 0.9 | — | 75.7 | 67.7 | 12.51 | 181 | Composited | baseline |
| Retina on | 102.9 / 104.6 / 103.7 | 103.8 | 0.8 | −0.2 (−0.1 %) | 74.6 | 57.2 | 12.34 | 180 | Composited, 1512x982 | no change, window a quarter of the screen |

**Result: no win, nothing adopted.**

- **Display capture** keeps Steep "Composited" (the HUD in every capture run). The game renders
  1512x982 pixels for a 3024x1964-pixel panel, so WindowServer still scales the frame, and
  capturing the display only adds cost: −2.5 % mean, 1 % low 73 instead of 78, p99 12.7 instead
  of 11.7 ms. It is a loss.
- **Retina mode** does not give the games more pixels. winemac then reports the display in
  pixels (3024x1964), and the games keep the render size they are configured for (Steep's
  `STEEP.ini` says 1512x982). One-armed cook's window becomes 1512x982 pixels, which is 756x491
  points, a quarter of the screen, and its frame rate does not change. Steep's window
  shrinks to 316x223 points in the top-left corner (window list taken 15 s into the warm-up of
  two Retina runs). For the rest of each run it stayed smaller than Wine's hidden 500x500
  windows, which the bench's screenshot picked instead. The bench now prefers on-screen windows.
  So the Retina rows measure the same render size in a smaller window and say nothing about
  Retina at native resolution. At native resolution a GPU-bound game renders four times the
  pixels. Retina mode is a sharpness option, not a performance one. It stays off by default,
  and Steep gets no Retina rule.
- Direct presentation was seen only under the lock screen (Method notes), and no setting tested
  here produces it with the screen unlocked.

## 4. to 6.

The DXMT failure below describes the unmodified release. Source-built DXMT now renders Steep;
see [section 8](#8-source-built-dxmt-and-metalfx-steep) for the workaround and follow-up.

**D3DMetal vs DXMT.** DXMT 0.81 is 40 % faster than D3DMetal 3.0 on One-armed cook (142.2 vs
102.0 FPS, p99 9.3 vs 12.5 ms), and renders it correctly (screenshot checked). Its GPU time is
lower too (4.85 vs 6.15 ms). DXMT does not run Steep: Steep's window stays on its splash screen
and no frame is ever presented. With DXMT's log on (possible after the env fix above), the last
message is `CreateMTLTextureDescriptorInternal: sample count 8 is not supported`. Steep creates
an 8-sample MSAA texture, which Apple GPUs do not support (1, 2 and 4 samples). D3DMetal handles
the same request. Steep's own settings (`STEEP.ini`) do not ask for 8x MSAA
(`MultisampleMode=1`). Upstream knows: [3Shain/dxmt#244](https://github.com/3Shain/dxmt/issues/244)
("`Steep` unconditionally requires sample count of 8", opened by the maintainer on 2026-10-21,
open). Steep creates the texture right after device creation without checking
`CheckMultisampleQualityLevels` and then uses the null result. A contributed fix (#243: clamp an
unsupported sample count to the highest supported one, enabled for steep.exe by a built-in
profile) was closed because the maintainer prefers to write it, and 0.81 (2026-12-08) does not
include it. We ship DXMT as a prebuilt release, so the options are to wait for the upstream fix
or to build DXMT from source with that clamp. This is the lead with the largest possible gain
for Steep: it is GPU-bound, DXMT used less GPU time on the control game, and DXMT's MetalFX
upscaling needs DXMT.

Because of Steep, `auto` stays on D3DMetal for D3D11. One game each way is too little evidence to
change the general default. Per the user, One-armed cook gets no per-game rule.

**D3DMetal knobs.** `D3DM_ENABLE_ASYNC_COMMIT=1` and `D3DM_MULTITHREADED_INTERFACE_ENABLE=1`:
no change on either game (tables above). Not adopted.

### Rosetta AVX off, MSync off (block 3)

Both settings are read when a process starts, so each configuration restarts Steam with the
bottle set to it (`ow bottle set steam avx|msync false`), and the game starts from that Steam.

**First attempt invalid, two bugs found.** The first block 3 (2026-12-12, 00:25 to 01:07) could
not measure either setting:

- *MSync off*: Steam never started. Its first process logged `err:sync:msync_init Failed
  bootstrap_look_up for wine-75e01c0-msync` and exited. The bundled `steam-client` entry set
  `msync: true`, and the launcher applied it to `steam.exe` over the bottle's value. Since Phase
  2B prep, Retina mode is written with a `reg add` before Steam starts. That process started the
  wineserver without MSync, and `steam.exe`, started with `WINEMSYNC=1`, could not reach the
  server's MSync port. Before that change `steam.exe` started the server itself, with MSync on,
  so a bottle's `msync: false` never took effect for Steam or its games.
- *AVX off*: the same entry set `avx: true`, so `steam.exe` got `ROSETTA_ADVERTISE_AVX=1` whatever
  the bottle said. Every game Steam starts inherits it: Wine builds a child's Unix environment
  from its Windows environment, which comes from the parent (checked: a `cmd` started by a
  `cmd` prints `ROSETTA_ADVERTISE_AVX=1` when the bottle's AVX is on and nothing when it is off).
  That attempt's "AVX off" runs therefore had AVX on, and matched the default (Steep 144.0 vs
  143.4).

Fix: MSync now comes only from the bottle (`WineEnvironment.build`). Compat entries and
per-game values are ignored, and `ow game set … msync` says so. The bundled entries no longer
pin `msync` or `avx` (test `testBundledEntriesLeaveMsyncAndAvxToTheBottle`). With the fixed
bundle, Steam starts with MSync off: its wineserver runs with `WINEMSYNC=0`. The rerun's
results:

**Steep, title screen (block 3, 2026-12-12, 01:24 to 01:57, AC)**

| Variant | Runs (FPS) | Mean | sd | Δ vs default | 1% low | 0.1% low | p99 ms | CPU % | Verdict |
|---|---|---|---|---|---|---|---|---|---|
| default (AVX on, MSync on) | 142.9 / 144.0 / 139.5 | 142.1 | 2.3 | — | 74.7 | 63.4 | 12.19 | 298 | baseline |
| Rosetta AVX off | 140.6 / 143.4 / 143.4 | 142.5 | 1.6 | +0.3 (+0.2 %) | 75.5 | 65.9 | 12.42 | 297 | no change |
| MSync off | 134.0 / 134.1 / 134.5 | 134.2 | 0.3 | −7.9 (−5.6 %) | 77.2 | 63.4 | 12.23 | 268 | loss |

**One-armed cook, main menu (block 3, control)**

| Variant | Runs (FPS) | Mean | sd | Δ vs default | 1% low | 0.1% low | p99 ms | CPU % | Verdict |
|---|---|---|---|---|---|---|---|---|---|
| default (AVX on, MSync on) | 103.1 / 103.8 / 103.9 | 103.6 | 0.5 | — | 78.3 | 72.8 | 12.22 | 180 | baseline |
| Rosetta AVX off | 103.6 / 103.3 / 103.4 | 103.4 | 0.2 | −0.2 (−0.1 %) | 79.7 | 74.3 | 12.03 | 179 | no change |
| MSync off | 95.1 / 95.0 / 95.7 | 95.2 | 0.4 | −8.3 (−8.1 %) | 68.3 | 54.9 | 13.64 | 182 | loss |

**Result.** MSync on is worth 6 to 8 % on both games and stays the default. Without it,
Steep's process used less CPU (268 % instead of 298 %) and ran slower, which fits threads
waiting on the wineserver for synchronization. AVX makes no difference on either game. It stays
on, as in CrossOver, so games that require AVX start.

## Recommendations

**Per-game rules (Steep).** The bundled `steep-d3dmetal` rule keeps Steep on **D3DMetal 3.0**.
Source-built DXMT with the MSAA workaround now runs Steep and wins the title-screen comparison
(152.1 vs 143.7 FPS, +5.8 %, above the variance threshold, section 9), but the coordinator kept it
opt-in, for three reasons: it uses 73 % more CPU (525 % vs 303 %), its
0.1 % low is worse (60.2 vs 71.8 FPS), and the HUD showed more GPU time per frame than D3DMetal.
In the world Steep is GPU-bound (about 12 of 14 ms) and already uses about 4.2 cores on D3DMetal,
so the title-screen gain may not carry over, and in-world rendering with clamped MSAA is
unverified. The user confirmed D3DMetal as Steep's default on 2026-12-13, so no in-world
comparison is planned. To try DXMT anyway: `ow game set steam 460920 backend dxmt`. MetalFX
remains an optional quality setting. In-world correctness and performance have not been tested; no game input was
automated.

**General defaults, unchanged.** Each is backed by the tables above.

| Setting | Default | Evidence |
|---|---|---|
| Graphics backend | `auto` (D3DMetal 3.0 for 64-bit D3D11) | DXMT: +40 % on One-armed cook, +5.8 % on Steep title (section 9); Steep gets its own rule, general auto stays unchanged |
| MSync | on | off: −5.6 % Steep, −8.1 % One-armed cook |
| Rosetta AVX | on | off: no change on either game |
| Thread QoS (`OPENWINDOW_THREAD_QOS`) | unset | user-interactive: no change on either game; Steep's threads already run above it |
| D3DMetal async commit, multithreaded interface | off | no change on either game |
| Retina mode | off | games keep their render size in a smaller window, Steep's window breaks |
| Display capture for fullscreen | off | −2.5 % on Steep, still Composited |
| Game Mode | not available | needs games exec'd from a `.app` (section 2) |

**Leads for Steep.** (1) Validate the title-screen DXMT win in world with the user's input.
(2) Lowering the game's render resolution while upscaling to the existing output is a separate
pairing for the user to decide; `STEEP.ini` has not been changed. The measured MetalFX settings
only increase output size, with an FPS cost relative to plain DXMT (section 9).
(3) Game Mode through a per-game `.app` loader (section 2), expected to be small.

## 7. MetalFX

DXMT 0.81 has `DXMT_METALFX_SPATIAL_SWAPCHAIN` (spatial upscaling in its swap chain), and only
with the DXMT backend. D3DMetal's MetalFX path (`D3DM_ENABLE_METALFX`) only replaces DLSS
calls, which neither game makes. The original DXMT release could not run Steep (section 4).
The source-built workaround now renders Steep with spatial upscaling at 1.5x and 2x; see
sections 8 and 9. This raises output resolution at the same game input size and is an image-quality
experiment, with its FPS cost judged against plain DXMT.


## 8. Source-built DXMT and MetalFX (Steep)

**2026-12-12: the MSAA workaround renders Steep's title screen.** Upstream main was still
v0.81, commit `ca4f7fb1865e8b5bf4e09026ed1763898b2e6709`, and issue #244 was still open.
`runtime/build-dxmt.sh` now builds that pinned source with the independently written
`runtime/patches/dxmt-steep-msaa.patch`. The built-in `steep.exe` profile clamps unsupported
MSAA requests to the highest supported lower sample count, using Metal's
`supportsTextureSampleCount`. Supported requests stay unchanged. For counts above 1, texture creation and both
multisample quality queries use the resolver; the legacy texture path for counts of 1 or less
is unchanged. Feature-support format flags remain consistent.
On this M1 Max, Steep's unchecked 8-sample allocation becomes a 4-sample allocation.
This workaround does not emulate shader reads of samples that the hardware cannot provide.

The assembled runtime passed **47/47 smoke checks with D3DMetal 3.0**, including the original
43 and four additional MSAA regressions. Generic and Steep executable profiles were tested
in both Windows architectures: device queries, texture allocation, shader draw, resolve and
pixel readback. The generic profile still rejects unsupported counts. Swift tests passed
**74/74**. Reproducible-build inputs, toolchain details and the build-footprint incident are
recorded in [BUILD_DEPS.md](../runtime/BUILD_DEPS.md) and
[SMOKE_RESULTS.md](../runtime/SMOKE_RESULTS.md).

**Correctness captures.** Patched DXMT reaches `PRESS ANY KEY`, with the mountain scene, logo
and title UI visible, as does D3DMetal 3.0. The live title camera and sun differ between captures,
so these establish visible rendering rather than pixel equality. One-armed cook still renders
its kitchen/menu on the source-built DXMT. No game input was automated; in-world correctness
has not been checked. The Steam process was started with the new runtime, and loaded DXMT
modules were checked against that runtime.

**MetalFX configuration.** DXMT's `CUSTOMIZATION.md` and `d3d11_swapchain.cpp` specify
`DXMT_METALFX_SPATIAL_SWAPCHAIN=1`, with
`DXMT_CONFIG=d3d11.metalSpatialUpscaleFactor=1.5;` or `2.0;`. The factor multiplies the
swapchain's **output** dimensions; it leaves the game's render/input resolution unchanged.
At the existing 1512x982 game setting, the Metal HUD confirms 2268x1473 output at 1.5x and
3024x1964 at 2x, using spatial scaling. Both have reached the title screen with visible terrain
and UI, including fresh sessions with diagnostic logging disabled. MetalFX is judged on image
quality against its FPS cost relative to **plain DXMT**, not as an FPS win. Lowering the game's
input size while keeping the desired output size is a separate lead for the user to decide;
`STEEP.ini` has not been changed.

Some earlier MetalFX launches stalled at a splash/blank window and recorded no drawable calls.
A diagnostic plain-DXMT retry stalled too. Fresh Steam sessions subsequently rendered plain
DXMT and both MetalFX factors. A separate swapchain probe also presented with Metal validation
for all three settings. The evidence does not establish a MetalFX-specific stall; repeated
Ubisoft Connect launches remain a confounder (see Method notes). Further comparisons restart
Steam before every variant and keep failed attempts separate from measurements.

**Initial locked-screen attempt (2026-12-12; superseded by section 9).** Correctness captures were taken while the
session was locked, when presentation behavior changes (Method notes). Their HUD FPS/GPU
values and drawable counts are excluded from performance results. The planned comparison was
three interleaved rounds of D3DMetal 3.0, patched DXMT, MetalFX 1.5x and MetalFX 2x, through
`ow bench`, with 60 s warm-up and 45 s sampled per run. A win requires a mean-FPS gap above
2 x the larger sample standard deviation; 1% lows, p99, CPU usage and screenshots accompany it.
Historical D3DMetal numbers above cannot substitute for a baseline in this block.
The table below records that initial blocked attempt; the completed unlocked comparison is in section 9.

| Variant | Mean FPS | sd | 1% low | p99 ms | CPU % | Verdict |
|---|---|---|---|---|---|---|
| D3DMetal 3.0 | — | — | — | — | — | awaiting valid run |
| Patched DXMT | — | — | — | — | — | renders; performance unmeasured |
| DXMT + MetalFX 1.5x | — | — | — | — | — | renders; performance unmeasured |
| DXMT + MetalFX 2x | — | — | — | — | — | renders; performance unmeasured |

The first D3DMetal benchmark waited for unlock from 07:23 to the agreed 07:37 deadline on
2026-12-12 and never launched a game. **Zero valid performance runs completed.** At 07:37,
Steam was restarted from `<workspaces>/ow-steep/.build/app/Open Window.app` and both app-ID
overrides were reset. Verification confirmed the app runtime, original bottle defaults
(`auto`, MSync on, AVX on, Retina off), preservation of existing executable overrides, no
running game and no remaining assertion owned by this test. Testing was paused pending the
coordinator's message; it resumed on 2026-12-13 (section 9).

At that point no backend or environment winner had been adopted. Section 9 records the later
backend decision; the general `auto` default remains unchanged.


Local evidence (images are kept under `.build/`, not committed):

| Capture | Full screenshot |
|---|---|
| D3DMetal 3.0 | [title](../.build/perf/steep-dxmt/correctness/d3dmetal.png) |
| Patched DXMT | [title](../.build/perf/steep-dxmt/correctness/dxmt.png) |
| MetalFX 1.5x | [title](../.build/perf/steep-dxmt/correctness/metalfx1.5.png) |
| MetalFX 2x | [title](../.build/perf/steep-dxmt/correctness/metalfx2.0.png) |
| One-armed cook, patched DXMT | [menu](../.build/perf/steep-dxmt/correctness/control-dxmt.png) |

These initial captures were locked-session correctness evidence only. The unlocked side-by-side
crop comparison is linked in section 9. The control image can contain player display names and
should remain local.

## 9. Unlocked Steep: DXMT and MetalFX (block 4)

**2026-12-13, 02:21 to 03:02 local time, AC, unlocked throughout.** Same M1 Max and
1512x982 game input as above; MSync on, AVX on, Retina off. Steam started from the source-built
test runtime after the user had closed Steam and the app. DXMT source commit
`ca4f7fb1865e8b5bf4e09026ed1763898b2e6709`, with the reviewed
`dxmt-steep-msaa.patch` (SHA-256
`3ae6fd6a7b1847a07a445f2e479b642e378eb941cc3dbed6b285415c5f6e3a5f`).

Three rounds ran in this order: D3DMetal 3.0, patched DXMT, MetalFX 1.5x, MetalFX 2x. Each variant
used a fresh Steam session to avoid the earlier Ubisoft launch hang, with a game-process guard
before every launch/restart. Each `ow bench` run used 60 s warm-up and 45 s sampled, with its
normal frame-log/CPU method and screenshot. All 12 runs succeeded; no lock interruptions,
retries or discarded runs. **Every screenshot was inspected: title scene, `PRESS ANY KEY`, and
Composited presentation.** D3DMetal's HUD identified Game Porting Toolkit 3.0; DXMT's identified
the pinned source build. No game input was automated.

| Variant | Runs (FPS) | Mean | sd | 1% low | 0.1% low | p99 ms | CPU % | Verdict |
|---|---|---|---|---|---|---|---|---|
| D3DMetal 3.0 | 142.1 / 144.5 / 144.4 | 143.7 | 1.3 | 81.4 | 71.8 | 11.67 | 303 | baseline |
| Patched DXMT | 151.7 / 153.0 / 151.4 | 152.1 | 0.8 | 81.7 | 60.2 | 10.86 | 525 | title-screen win; opt-in (user kept D3DMetal) |
| DXMT + MetalFX 1.5x | 149.0 / 148.6 / 148.4 | 148.7 | 0.3 | 82.9 | 63.8 | 10.82 | 519 | quality option; 2.2% FPS cost vs DXMT |
| DXMT + MetalFX 2x | 146.2 / 146.1 / 145.8 | 146.0 | 0.2 | 81.3 | 59.0 | 10.91 | 509 | quality option; 4.0% FPS cost vs DXMT |

**Plain DXMT wins by 8.39 FPS (+5.8 %).** The required margin is
`2 x max(1.327, 0.837) = 2.65` FPS. The sample standard deviation is computed from
the three run averages. Low/p99/CPU columns are means of the three per-run values, as in earlier
blocks. The p99 improves from 11.67 to 10.86 ms; the 1% low is nearly unchanged
(81.4 vs 81.7). The mean 0.1% low falls from 71.8 to 60.2 FPS, so the worst tail is not
uniformly better despite the higher mean FPS and lower p99. CPU use rises from 303 % to 525 %, about
73 % more CPU time per second (100 % is one core). This is a modest Steep title-screen win,
not the control game's 40 % gain. `ow bench` does not sample GPU execution time; the result does
not establish a GPU-time reduction or predict the in-world FPS gain. At capture time the HUD
showed 5.79–5.97 ms of GPU time on D3DMetal and 6.14–6.39 ms on plain DXMT. These are
animated-scene snapshots, not sampled GPU means; they do not support claiming the control
game's GPU-time advantage for Steep.

**Decision (coordinator): DXMT stays opt-in for Steep.** The agent's commit switched the bundled
rule to `dxmt`; the merge reverted that one change. The title-screen win is real, but the DXMT
frames cost more GPU time (HUD snapshots above) and far more CPU, and the 0.1 % low regressed.
The title screen is light enough that D3DMetal's submission overhead dominates; in the world,
where Steep is GPU-bound, the extra GPU time per frame could cancel the gain. Promote DXMT only
after an in-world comparison (user presses Space at `PRESS ANY KEY`, then hands off for a minute)
and an in-world visual check of the clamped MSAA. The bundled-rule test checks D3DMetal and an
empty env. The general `auto` default is unchanged.

**Decision (user, 2026-12-13): keep D3DMetal.** The in-world comparison above is dropped. DXMT
stays available per game as an opt-in.

**MetalFX is a quality option.** It renders the same 1512x982 input. At 1.5x the HUD confirms
2268x1473 spatial output, at a 3.39 FPS (2.2 %) cost relative to plain DXMT.
At 2x it confirms 3024x1964, the panel's native pixel dimensions, at a 6.03 FPS
(4.0 %) cost. Both preserve the visible terrain, logo and title prompt, with no missing
scene elements observed. They are not labelled FPS wins or enabled by default. Larger output
alone does not establish a perceptual quality win: inspect the native screenshots and UI crops;
the moving camera/sun prevents a pixel-matched terrain comparison, and motion quality was not
assessed. Lowering internal render resolution while upscaling is a separate user-decided lead;
`STEEP.ini` was not changed.

Local artifacts under `<repo>/.build/perf/steep-dxmt/` (not committed):

| Variant | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| D3DMetal 3.0 | [PNG](../.build/perf/steep-dxmt/d3dmetal-round1.png) | [PNG](../.build/perf/steep-dxmt/d3dmetal-round2.png) | [PNG](../.build/perf/steep-dxmt/d3dmetal-round3.png) |
| Patched DXMT | [PNG](../.build/perf/steep-dxmt/dxmt-round1.png) | [PNG](../.build/perf/steep-dxmt/dxmt-round2.png) | [PNG](../.build/perf/steep-dxmt/dxmt-round3.png) |
| DXMT + MetalFX 1.5x | [PNG](../.build/perf/steep-dxmt/metalfx1.5-round1.png) | [PNG](../.build/perf/steep-dxmt/metalfx1.5-round2.png) | [PNG](../.build/perf/steep-dxmt/metalfx1.5-round3.png) |
| DXMT + MetalFX 2x | [PNG](../.build/perf/steep-dxmt/metalfx2-round1.png) | [PNG](../.build/perf/steep-dxmt/metalfx2-round2.png) | [PNG](../.build/perf/steep-dxmt/metalfx2-round3.png) |

[Local side-by-side logo and prompt crops](../.build/perf/steep-dxmt/quality.html) compare round 2
at the same source-pixel coordinates, without changing the PNG files. The page shows one source
pixel per CSS pixel and links each full image. Background lighting differs, so compare static
UI edges rather than treating the terrain as a controlled quality reference. This page and the
images exist only in the test worktree. `summary.json` holds the computed results and report
paths; `experiment.json` records the runtime manifest, order and screenshot-review ledger.

**Cleanup.** The app-ID override was reset and `ow kill steam` completed. Steam and the native
app were left closed, as they had been before this block. Bottle defaults and other per-game
overrides were verified against the night-session snapshot. No sleep assertion was started or
stopped by this session; the coordinator's assertion was left untouched. The earlier smoke
result remains 47/47 for these runtime binaries. The full Swift suite, including the updated
bundled-rule test, passed **74/74**; log: `<repo>/.build/logs/swift-test-dxmt-final.log`.
