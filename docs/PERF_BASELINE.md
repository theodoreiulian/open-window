# Performance baseline (Phase 2A)

Measured 2026-12-09 on an Apple M1 Max MacBook Pro (MacBookPro18,4, 120 Hz
ProMotion display) with macOS 27.0.1, using the signed app from the
`ow-steep` worktree. The runtime is CodeWeavers Wine 26.3.0 with Open Window's
patches, D3DMetal 3.0 imported. Nothing is tuned. These are today's defaults
of the user's `steam` bottle (backend `auto`, so D3DMetal for both x86_64
games; MSync and Rosetta AVX on), including one setting the user chose: the
Metal HUD is on for both games through their executable-keyed per-game
overrides, so the user sees FPS. The HUD costs both games the same.

## Tools

### Per-game settings: `ow game`

```sh
ow game get   <bottle> <appid|exe> [--json]
ow game set   <bottle> <appid|exe> <key> <value>
ow game reset <bottle> <appid|exe> [<key>]
```

Keys: `backend` (auto, d3dmetal, dxmt, dxvk, wined3d), `metalHUD`, `env.NAME`,
`dll.NAME` (n, b, n,b, b,n or d), `appendArgs` (space-separated or a JSON
array), `msync`, `avx`, `retina` and `args`. A game is a Steam app ID, stored
as `"460920"` as the app writes it (a legacy `steam:460920` key is folded
in), or an executable name. Every change rewrites the bottle's runtime
compat file, so it applies at the game's next start without restarting
Steam.

`backend`, `metalHUD`, `env`, `dll` and `appendArgs` reach every process of
the game, including the ones Steam starts. The runtime hook matches the app
ID that Steam puts in each game process's Windows environment (`SteamAppId`).
The precedence rules are in [runtime/BACKENDS.md](../runtime/BACKENDS.md).
`avx` cannot change inside a running process: Rosetta reads it at exec.
`args` travel only with Open Window's own `steam.exe -applaunch`. These two
apply only when Open Window starts the process itself, and `ow game set` says
so. `msync` and `retina` have no per-game effect at all: MSync is a mode of
the bottle's wineserver that every process must share, and winemac reads
Retina mode from the bottle's registry. Until Phase 2B the
bottle setting itself was never applied either (see PERF_EXPERIMENTS.md). The app's game settings sheet now offers
only the settings that reach games Steam starts, and keeps any other stored
values.

### Benchmarks: `ow bench`

```sh
ow bench <bottle> <appid> [--variant NAME[=KEY=VALUE,...]]... \
    [--warmup S] [--duration S] [--runs N] [--screenshot] [--json]
```

Steam must already run in the bottle. For each variant and run, `ow bench`:

1. waits while any Steam game is running (`steamapps\common\` in a process
   command line), polling every 15 s for up to `--idle-wait` (30 min). It
   never closes a game it did not start;
2. stores the variant's keys plus `OPENWINDOW_FRAME_LOG=<run directory>` as a
   temporary per-game override for the app ID;
3. starts the game through Steam (`steam.exe -applaunch`), and waits until
   one of the game's processes owns a window of at least 320x240 pt;
4. waits `--warmup`, samples for `--duration` (with `--screenshot`, captures
   the game window halfway through), and reads the frame logs;
5. closes the game: a polite `taskkill /pid` for each process Steam tracks for
   the app in `logs/gameprocess_log.txt`, the newest first, then forced, and
   only then `SIGKILL` for any process left in the game's install folder.
   Steam itself is never touched;
6. restores the previous per-game override (also on Ctrl-C), waits
   `--cooldown`, and moves on.

The report goes to `~/Library/Caches/OpenWindow/bench/<bottle>-<appid>-<UTC
time>/report.json`, next to each run's frame logs and screenshot. Per run, it
gives the average FPS, the 1% and 0.1% lows (1000 divided by the mean of the
slowest 1% or 0.1% of frame times, at least one frame), frame-time p50, p95,
p99 and maximum, and the CPU use of the presenting process and of all the
game's processes. CPU is `proc_pid_rusage` user plus system time over the
sampled wall time, in percent of one core. A cross-check against `ps -o time`
on the running Steep process agreed to 0.01 s. Per variant it adds the mean,
standard deviation, minimum and maximum of the average FPS, and the means of
the other figures. GPU time is not measured (`gpuMs` is null), because the
frame log has no GPU timing.

### Frame-time source

Metal HUD logging was tried first. With `MTL_HUD_LOG_ENABLED=1`,
`MTL_HUD_LOG_SHELL=1` and `MTL_HUD_PATH` set for One-armed cook, nothing
appeared on stderr, in the unified log or in that directory. The shared cache
of macOS 27 only names `MTL_HUD_ENABLED` and `MTL_HUD_PATH`, and the HUD is
drawn by `MTLHUDService`. D3DMetal's `D3DM_SHOW_HUD_STATS` only adds lines to
the on-screen HUD. DXMT 0.81 has no statistics output. MoltenVK's
performance logging would cover DXVK only.

So the runtime hook samples frames itself (runtime/BACKENDS.md, "Frame
log"). When `OPENWINDOW_FRAME_LOG` is set, `cxcompatdb.so` replaces
`-[CAMetalLayer nextDrawable]` and appends `CLOCK_UPTIME_RAW` nanoseconds plus
the layer address per call. D3DMetal, DXMT and MoltenVK take one drawable per
presented frame, so the intervals of the busiest layer are frame times. The
cost is one `write(2)` of about 30 bytes per frame. `ow bench` reads the same
clock. WineD3D (OpenGL) is not covered.

**Check against the Metal HUD (One-armed cook, menu scene).** The game window
was captured four times, 5 s apart, at recorded `CLOCK_UPTIME_RAW` times. The
frame log was then averaged over the second before each capture:

| Capture | Metal HUD FPS | HUD frame interval | Frame log FPS (1 s before) |
| --- | --- | --- | --- |
| 1 | 98.67 | 10.13 ms | 100.6 |
| 2 | 100.70 | 9.93 ms | 101.6 |
| 3 | 100.06 | 9.99 ms | 100.6 |
| 4 | 99.49 | 10.05 ms | 98.3 |
| Mean | 99.73 | | 100.3 (101.2 over the whole 17.3 s span) |

The two sources agree within 2% at each capture and 0.6% on average. The HUD
averages over its own window, which is not documented, so single readings
differ by a frame or two.

## Results

### One-armed cook (1977530), main menu

The menu loads without input: a kitchen scene with an idle character,
"Play", "Inventory" and "Catering". `ow bench steam 1977530 --runs 3 --warmup
30 --duration 60 --screenshot`. The window appeared 4.6 to 4.7 s after
launch. Each run closed politely (exit code 0).

| Run | Avg FPS | 1% low | 0.1% low | p50 | p95 | p99 | Max | Frames | CPU |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 101.62 | 73.8 | 58.0 | 9.80 ms | 11.20 ms | 12.51 ms | 23.1 ms | 6395 | 186% |
| 2 | 101.22 | 69.1 | 39.5 | 9.84 ms | 11.32 ms | 12.63 ms | 78.9 ms | 6472 | 184% |
| 3 | 101.17 | 72.7 | 58.4 | 9.85 ms | 11.29 ms | 12.80 ms | 18.7 ms | 6226 | 183% |
| Mean | **101.34** (sd 0.24) | 71.9 | 52.0 | 9.83 ms | 11.27 ms | 12.65 ms | | | 184% |

Run-to-run variance is small: average FPS within 0.45%, p99 within 0.3 ms.
The 0.1% low depends on a single frame per minute (run 2's 79 ms hitch), so
compare 0.1% lows only across several runs.

### Steep (460920)

Without input, Steep stops at its title screen: the STEEP logo over a live
mountain backdrop with a moving sun, and "PRESS ANY KEY". All three captures
show it. Ubisoft Connect signs in by itself in between.
`ow bench steam 460920 --runs 3 --warmup 120 --duration 60 --launch-timeout
300 --screenshot`. The game window appeared 15.8 to 16.9 s after launch,
since Ubisoft Connect was already running from an earlier launch. Each run
closed politely: the game and `UbisoftGameLauncher.exe` exited with 0, and
the `-uplay_steam_mode` stub with 42, its normal hand-off code.

| Run | Avg FPS | 1% low | 0.1% low | p50 | p95 | p99 | Max | Frames | CPU |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 119.47 | 85.1 | 34.9 | 8.34 ms | 9.27 ms | 9.50 ms | 86.2 ms | 7617 | 257% |
| 2 | 135.30 | 78.7 | 69.4 | 6.38 ms | 11.59 ms | 12.18 ms | 16.8 ms | 8647 | 308% |
| 3 | 134.96 | 77.4 | 63.4 | 6.40 ms | 11.65 ms | 12.22 ms | 17.6 ms | 8454 | 307% |
| Mean | **129.91** (sd 9.04) | 80.4 | 55.9 | 7.04 ms | 10.84 ms | 11.30 ms | | | 291% |

Runs 2 and 3 agree within 0.3%. Run 1 is 12% slower, with a different shape:
a higher median (8.34 ms) but a tighter tail, and 50 fewer points of CPU.
Its HUD capture reads 91 FPS with spikes in the frame-interval graph, against
131 FPS in runs 2 and 3. The cause is not identified. It was the first launch
after a play session, so a warm machine, shader or pipeline caches, and the
title backdrop's time of day are candidates. Until that is settled, compare
Steep variants on the median of at least three runs, or on runs 2 to n. The
title screen is not representative of gameplay: earlier in-world runs, with
the user playing, measured 66.7 to 71.0 FPS at about 420% CPU.

## Variance and method notes

* Report the mean of three runs. A single 60 s run has 0.25% noise on One-armed
  cook. The 1% low is stable to a few FPS, and the 0.1% low and the maximum
  frame time depend on single hitches.
* The game must keep focus. A game that loses focus or is minimised stops
  presenting. In one Steep run the frame log ended 11 s into the warm-up, and
  `ow bench` marked the run failed ("no frames"). Nobody may play or switch
  apps while a run is open. Player input changes the scene, and with it the
  numbers: Steep runs with the user playing measured 66.7 to 71.0 FPS, with
  1% lows down to 9.4 FPS, so they are discarded.
* Read the scene from the screenshot, not the frame rate. Steep's title
  screen ran at 119.5 to 135.3 FPS, above the display's 120 Hz, so no refresh
  cap applies there.
* Steam must already run, and it must not be started by `ow steam run`: the
  `steam.exe -applaunch` process used to carry the game's per-game
  environment, and when no Steam ran, it became the Steam client with that
  environment in every Steam process. `SteamManager.launchGame` no longer
  does this (see below).
* Do not rebuild or replace the app bundle while Steam runs from it. New
  processes then load the replaced runtime files under the old wineserver.
  One launch crashed in `ntdll` this way, and none did after a clean restart.

## Bugs found and fixed along the way

| Problem | Fix |
| --- | --- |
| Per-game overrides keyed by app ID (what the app writes) never reached games Steam starts: the hook matched only `exeName` | The hook reads `SteamAppId` (or a plain `SteamGameId`) from the process's Windows environment and layers exe, app-ID and exe+app-ID rules (BACKENDS.md). Smoke tests `steam-appid-{x86_64,i686}` and `steam-appid-none-*` |
| Wine starts a child with its parent's Unix environment, so `getenv("SteamAppId")` sees nothing in a game Steam starts | The hook reads `ProcessParameters->Environment` instead |
| The hook ignored `dllOverrides` | Applied per process through CodeWeavers' `add_load_order_override` |
| `SteamManager.launchGame` put per-game and compat environment on `steam.exe -applaunch`. With Steam not yet running, that process became the Steam client and spread the game's settings (here `OPENWINDOW_FRAME_LOG`) to all 34 Steam processes | The `-applaunch` process gets the bottle environment only. The game's settings reach it through the hook. Test `testSteamLaunchSteamAndLaunchGameModes` checks the environment |
| Per-game `appendArguments` did not exist | `PerGameOverride.appendArguments`, merged after the database's arguments |
| Saving game settings in the app did not rewrite the runtime compat file, so a running Steam kept the old rules | `PerGameSettings.store` writes `bottle.json` and the runtime file together (used by the app, `ow game` and `ow bench`) |
| `ow bench` closed only the windowless launcher: Steam writes `gameprocess_log.txt` with CRLF, and Swift treats `"\r\n"` as one `Character`, so splitting on `"\n"` saw one line | Split on any newline (`SteamGameProcessLog`, with a CRLF unit test) |

## What a user can do for an in-world Steep measurement

The title screen needs one key press, and the game cannot be benchmarked
in-world without it. The bench does not script input. For an in-world
baseline the user would:

1. Start the run, for example `ow bench steam 460920 --runs 3 --warmup 150
   --duration 60 --screenshot`, with nothing else in focus.
2. When the "PRESS ANY KEY" title screen appears (about 20 s after launch),
   press one key, Space, once.
3. Leave keyboard, mouse and focus alone. Steep loads the last location,
   which was the Whymper extreme race in this bottle. One capture from the
   user's session showed it stopped at "Try again". Whether that scene holds
   still for a whole minute without input was not verified, and a moving or
   crashing skier changes the numbers.
4. Repeat steps 2 and 3 for each run. The warm-up has to cover the key press
   and the load (about 60 s), hence 150 s.

A later harness option could pause after the window appears and wait for the
user to confirm, so the measurement does not depend on timing.
