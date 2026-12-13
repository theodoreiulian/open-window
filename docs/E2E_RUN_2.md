# End-to-end run 2: bundled app, new bottle

Run on 2026-12-08 on an Apple M1 Max with macOS 27.0.1, from the worktree at
`<workspaces>/ow-runtime`. The app bundle was built by `scripts/bundle-app.sh`
at commit `e2b6b47` and embeds the runtime from `.build/dist/runtime` (CodeWeavers Wine
26.3.0 with the Open Window patches, DXMT 0.81, DXVK-macOS 1.10.3, MoltenVK
1.4.2). D3DMetal 3.0 was imported but is not used by the Steam UI. The user's
logged-in `steam` bottle was downloading a game throughout and was never
targeted.

## Bundle

* `scripts/bundle-app.sh` embedded the runtime at
  `Open Window.app/Contents/Resources/runtime` and signed innermost code first.
  `codesign --verify --deep --strict` reports the app as valid on disk and
  satisfying its designated requirement. All 43 embedded runtime Mach-O files
  also verify individually.
* The bundled `Contents/MacOS/ow runtime info --json`, run with `OW_RUNTIME`
  unset, reports `source: appBundle`, version 26.3.0, rooted at
  `.../Open Window.app/Contents/Resources/runtime`.
* The app was started with `open`. Its main window ("Library", 1080x720,
  captured with `screencapture -x -o -l <CGWindowID>`) showed the library of
  the active `steam` bottle: two installed games with header art, the
  "Open Steam" button, and "Idle, No Wine processes" in the sidebar. There was
  no error alert. The app was quit through AppleScript, and quitting stops
  only its polling.

## Sequence

Every command used the bundled `ow` with `OW_RUNTIME` unset. The bottle name
was fixed to `e2e` in the harness, because `ow steam install` and
`ow steam launch` default to the `steam` bottle.

```sh
scripts/footprint-check.sh --live-home -- run-e2e.sh <bundled ow> ...
#   ow bottle create e2e
#   ow steam install --bottle e2e
#   ow steam launch --bottle e2e
#   wait for the e2e "Sign in to Steam" window, capture it 3 times
#   ow kill e2e
ow bottle delete e2e --yes
```

| Step | Result | Time |
| --- | --- | --- |
| `ow bottle create e2e` | Created. The only Windows profile is `C:\users\user` (`windowsUser: user` reaches Wine as `OW_WINDOWS_USER`) | 17 s |
| `ow steam install --bottle e2e` | Downloaded and installed VC++ 2015-2022 x86 and x64, downloaded `SteamSetup.exe`, verified its Valve Authenticode signature (sha256 `7d365453...a12bcb`) and installed Steam | 15 s |
| `ow steam launch --bottle e2e` | Launched Steam detached. Steam self-updated to 64-bit | 0 s (returns at once) |
| "Sign in to Steam" window | 700x440 pt window on screen | 61 s after launch |
| Captures | 20, 40 and 60 s after the window appeared | 60 s |
| `ow kill e2e` | Stopped Wine processes in bottle `e2e`. No process kept a file of the bottle open afterwards | 0 s |
| `ow bottle delete e2e --yes` | Deleted bottle `e2e` | under 1 s |

The harness attributed the window to `e2e` with `lsof`: most of its
`steamwebhelper.exe` process's open bottle files were under `Bottles/e2e/`. Wine rewrites a process's
argv and environment, so `ps` cannot show `WINEPREFIX`. The user's Steam
window belonged to a different process, with files open under `Bottles/steam/`.

## Sign-in window

All three captures (local, gitignored: `.build/e2e/signin-{20,40,60}s.png`)
show the full sign-in form: the Steam logo, the account name and password
fields, "Remember me", the Sign in button, and "OR SIGN IN WITH QR" with a
rendered QR code. Pixel analysis of each 1400x880 px capture found 1218
colours. The QR panel is about 34 % dark and 65 % light, and its pixels differ
in every capture, so Steam was refreshing the QR challenge over a live
connection to its CM servers. Nobody signed in.

## Footprint

`footprint-check.sh --live-home` listed every path under `~` modified during
the sequence and exited 1 with 219 paths outside section 3. Every one was
written by another process:

* Chrome and Gemini caches.
* AddressBook, Spotlight and other macOS daemons, preferences, and group or
  daemon containers.
* Universal Audio.
* The Orca app, another agent's worktree, and this agent's session transcript.

None mentions Wine, Steam, Open Window or a bottle. There was no Foundation
URL cache or HTTP storage for `ow`, `OpenWindowApp` or
`dev.openwindow.OpenWindow`.

Open Window's writes outside the three section 3 roots were limited to the
macOS-managed Metal caches allowed by ARCHITECTURE.md section 3:

| `DARWIN_USER_CACHE_DIR` entry | Files written |
| --- | --- |
| `dev.openwindow.OpenWindow.wineloader` | 2 (`com.apple.metal` function and library lists) |
| `d3dm` | 0 |
| `dxmt` | 0 |

Inside section 3, the run created the bottle, `compat/merged/e2e.json`,
`Caches/OpenWindow/shaders/e2e/{dxmt,dxvk}`, the VC++ and Steam downloads, and
`Logs/OpenWindow/e2e/` (including `dxvk/`).

## The `steam` bottle

* Every command named `e2e`. `--bottle e2e` was hard-coded in the harness.
* The modification time and size of `Bottles/steam/bottle.json` and of the
  legacy `compat/merged.json` were identical before and after both attempts.
* The user's Steam process kept running throughout.
* Before this run, every launch rewrote one shared `compat/merged.json` with
  the launching bottle's per-game rules. Commit `0add522` split it into
  `compat/merged/<bottle>.json`. Without that change, the `e2e` launch would
  have dropped the `steam` bottle's `OAC-Win64-Shipping.exe` Metal HUD rule for
  processes the running Steam starts later.

## Attempt 1

An earlier attempt ran the same sequence and reached the same sign-in window
with a QR code (`.build/e2e/attempt1-signin.png`). Its harness identified the
bottle with `ps eww`, which cannot read Wine processes' environment, so it
never recognised the window. A timeout would also have made
`footprint-check.sh` abort under `set -e` before its checks. The attempt was
stopped, `e2e` was killed and deleted, and the harness and the script were
fixed (`586f6e2`). The run recorded above is attempt 2, from a fresh bottle.

## Problems found and fixed

| Commit | Problem |
| --- | --- |
| `0add522` | One global `compat/merged.json` carried bottle-specific per-game rules, so a launch in one bottle changed another running bottle's rules |
| `e2b6b47` | `FileManager.homeDirectoryForCurrentUser` follows `CFFIXED_USER_HOME`, so the isolated `footprint-check.sh` run counted as the real home. Its `ow uninstall --all` deleted the real `DARWIN_USER_CACHE_DIR/dev.openwindow.OpenWindow.wineloader`, a regenerable Metal cache that contained only this session's smoke-test caches (the live `steam` bottle runs an older runtime whose loader still uses CrossOver's cache directory). The real home now comes from `getpwuid`, and a canary file in that directory survives the isolated check |
| `586f6e2` | `ow bottle delete` left `compat/merged/<bottle>.json` and `Caches/OpenWindow/shaders/<bottle>`. Seen in this run and removed by hand afterwards. Rechecked with the rebuilt bundle: create then delete leaves nothing |
| `586f6e2` | `footprint-check.sh --live-home` skipped its checks when the wrapped command failed |
