# Open Window

[![CI](https://github.com/theodoreiulian/open-window/actions/workflows/ci.yml/badge.svg)](https://github.com/theodoreiulian/open-window/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Open Window runs Windows Steam and Windows games on Apple Silicon Macs. It is
free and open source.

It works the way CrossOver does, rebuilt from open-source parts: a Wine runtime
built from CodeWeavers' LGPL sources, running under Rosetta 2, with Direct3D
translated to Metal. Apple's D3DMetal is supported, but you import it from
your own Game Porting Toolkit download. Open Window never ships it.

## Status

Early, and built from source only; there is no prebuilt release yet.

- Windows Steam installs, logs in and runs.
- Tested games: Steep and One-armed cook (both Direct3D 11).
- Direct3D 9 and 12 games are not tested yet.

## Requirements

- An Apple Silicon Mac with macOS 14 or later
- Rosetta 2 (`softwareupdate --install-rosetta`)
- Xcode, to build
- Optional, for the D3DMetal backend: Apple's Game Porting Toolkit
  ("Evaluation environment for Windows games"), downloaded from Apple's
  developer site

## Build

1. Build the Wine runtime and graphics layers by following
   [runtime/BUILD_DEPS.md](runtime/BUILD_DEPS.md). Everything builds under
   `.build/`.
2. Build the app:

   ```sh
   scripts/bundle-app.sh
   open ".build/app/Open Window.app"
   ```

## Use

In the app:

1. Create the `steam` bottle and install Steam from the welcome card.
2. To use D3DMetal, open Settings and choose **Import D3DMetal…**, then select
   a mounted or extracted Game Porting Toolkit directory (containing
   `external/` and `wine/`, `lib/`, or `redist/lib/`). To import directly from
   a `.dmg` disk image, run `runtime/import-d3dmetal.sh`.
3. Click **Open Steam**, or **Play** on an installed game. The gear button
   next to **Play** holds that game's settings, such as its graphics backend.

Bottle, Steam, game and runtime management are available from the `ow`
command-line tool inside the app bundle (`Open Window.app/Contents/MacOS/ow`);
to import D3DMetal, use Settings or `runtime/import-d3dmetal.sh`:

```sh
ow bottle create steam
ow steam install
ow steam launch
ow steam games
ow steam run 460920                            # launch a game by Steam App ID
ow game set steam 460920 backend dxmt          # per-game graphics backend
ow game reset steam 460920
```

Run `ow help` for the full list, including `bench` for frame-time benchmarks
and `uninstall`.

## Graphics backends

| Backend | Translates | Notes |
|---|---|---|
| D3DMetal | Direct3D 11/12 to Metal | Apple's; imported from your own Game Porting Toolkit download; 64-bit games only |
| DXMT | Direct3D 10/11 to Metal | Built from source; macOS 15 or later |
| DXVK + MoltenVK | Direct3D 10/11 to Vulkan to Metal | |
| wined3d | Direct3D 8–11 to OpenGL | Built into Wine; handles Direct3D 9 |

`auto` uses D3DMetal when it is imported and the game is 64-bit, then DXMT,
then wined3d. Bundled rules in
[compatdb.json](Sources/OpenWindowKit/Resources/compatdb.json) set the backend,
environment and DLL overrides for specific games. Details are in
[runtime/BACKENDS.md](runtime/BACKENDS.md).

## Files on your Mac

Open Window writes only to these places, and `ow uninstall --all` (or
**Remove All Open Window Data** in Settings) removes them:

- `~/Library/Application Support/OpenWindow/` for bottles, imported D3DMetal and settings
- `~/Library/Caches/OpenWindow/` for `downloads/`, `shaders/`, Steam artwork in
  `headers/` and benchmark outputs in `bench/`
- `~/Library/Logs/OpenWindow/` for logs

macOS also keeps Metal shader caches in its own cache folder. Details are in
[ARCHITECTURE.md §3](ARCHITECTURE.md).

## Documentation

- [ARCHITECTURE.md](ARCHITECTURE.md): how it works, and the rules every change follows
- [PLAN.md](PLAN.md): status and open work
- [docs/PERF_EXPERIMENTS.md](docs/PERF_EXPERIMENTS.md): performance measurements
- [docs/teardown/](docs/teardown/): notes on how CrossOver works

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems
privately, as described in [SECURITY.md](SECURITY.md).

## License

Open Window's own code is under the [MIT License](LICENSE). The Wine runtime
and graphics layers it builds keep their own licenses (Wine is LGPL); their
texts are in [runtime/licenses/](runtime/licenses/). D3DMetal is licensed by
Apple and is never included in this repository or in builds.

Open Window is not affiliated with Valve, Apple or CodeWeavers. Steam is a
trademark of Valve Corporation.
