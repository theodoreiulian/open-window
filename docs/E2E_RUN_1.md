# E2E Run 1 — Phase 1 End-to-End Verification

## Stage 1 — Runtime, D3DMetal 3.0, Bottle Creation, Steam Install & Login Window Launch

**Date:** 2026-12-08 (UTC `2026-12-08T17:24Z`–`2026-12-08T17:30Z`, local `18:24`–`18:30`)  
**Workspace:** `<workspaces>/ow-app` (`HEAD` at `c253209`)  
**Host Environment:** macOS `27.0.1` (Build `26A434`), Apple Silicon (`arm64`, Apple M1 Max), Rosetta 2 available  
**Runtime Snapshot (`SNAP`):** `<workspaces>/ow-app/.build/runtime-snapshot` (APFS clone of `<workspaces>/ow-runtime/.build/dist/runtime`, Wine `26.3.0`, `x86_64`)  
**CLI Binary (`OW`):** `<workspaces>/ow-app/.build/out/Products/Release/ow`

---

### 1. Pre-Run State & Runtime Snapshot

- `~/Library/Application Support/OpenWindow` was absent before Stage 1 started.
- Pre-existing entries in `$(getconf DARWIN_USER_CACHE_DIR)/d3dm` (`/var/folders/m1/xbrkmh5d1ld7khl6yp4422v40000gp/C//d3dm`):
  - `OAC-Win64-Shipping.exe/shaders.cache/{MTLGPUFamilyApple7_0,16777235_530}` (Dec 8 17:52)
  - `d3d-x86_64.exe/shaders.cache/{MTLGPUFamilyApple7_0,16777235_530}` (Dec 8 17:46 / 18:22)
  - `steam.exe/shaders.cache` (Dec 8 16:51, empty dir)
  - `steamsysinfo.exe/shaders.cache` (Dec 8 16:51, empty dir)
  - `steamwebhelper.exe/shaders.cache` (Dec 8 16:51, empty dir)
- Runtime snapshot cloned cleanly via `cp -cR`:
  ```bash
  rm -rf .build/runtime-snapshot
  cp -cR <workspaces>/ow-runtime/.build/dist/runtime .build/runtime-snapshot
  ```
- Before importing D3DMetal, `OW_RUNTIME="$SNAP" "$OW" runtime info --json` reported `runtime.version: "26.3.0"`, `runtime.arch: "x86_64"`, `rosetta.isRosettaAvailable: true`, `d3dmetal.installed: []`, and `availableBackends: ["dxmt", "dxvk", "wined3d"]`.

---

### 2. D3DMetal 3.0 Import

Confirmed `import-d3dmetal.sh` takes `VERSION APPLE_GPTK_DMG_OR_FOLDER` (no `--help` flag; prints usage when `$# != 2`).

**Command & Timing:**
```bash
HOME="$HOME" <workspaces>/ow-runtime/runtime/import-d3dmetal.sh 3.0 ~/Downloads/Evaluation_environment_for_Windows_games_3.0.dmg
```
- **Result:** Exit `0` in **0.87s**
- **Installed at:** `~/Library/Application Support/OpenWindow/Components/d3dmetal/3.0`

**Verification (`OW_RUNTIME="$SNAP" "$OW" runtime info --json`):**
- `runtime.version`: `"26.3.0"` (`schemaVersion: 1`, `source: "environmentOverride"`)
- `runtime.arch`: `"x86_64"`
- `rosetta`: `isAppleSilicon: true`, `isCurrentProcessTranslated: false`, `isRosettaAvailable: true`
- `d3dmetal.latestVersion`: `"3.0"`
  - `rootPath`: `~/Library/Application Support/OpenWindow/Components/d3dmetal/3.0`
  - `externalPath`: `~/Library/Application Support/OpenWindow/Components/d3dmetal/3.0/external`
  - `d3dSharedLibraryPath`: `~/Library/Application Support/OpenWindow/Components/d3dmetal/3.0/external/libd3dshared.dylib`
  - `winePath`: `~/Library/Application Support/OpenWindow/Components/d3dmetal/3.0/wine`
- `availableBackends`: `["dxmt", "d3dmetal", "dxvk", "wined3d"]`
- `translocation.isTranslocated`: `false`

---

### 3. CLI E2E Sequence (Wrapped in `./scripts/footprint-check.sh --live-home`)

The full 3-step sequence below was executed inside a single `./scripts/footprint-check.sh --live-home -- ...` invocation (total wall time `2m31s`, inner E2E script exited `0`; `footprint-check.sh --live-home` exited `1` due to host/background paths analyzed in §5 below).

#### 3a. Bottle Creation (`OW_RUNTIME="$SNAP" "$OW" bottle create steam`)

- **Timing:** **14.21s** (exit `0`)
- **Output:** `Bottle 'steam' ready at ~/Library/Application Support/OpenWindow/Bottles/steam`
- **Bottle Safety Checks:**
  - `dosdevices/`: contains only `c: -> ../drive_c`. **Confirmed NO `z:`, `Z:`, `y:`, or `Y:`.**
  - `drive_c/users/*`: CrossOver Wine 26.3.0 creates `crossover` and `Public` user profiles (rather than host username `<user>`). Verified **zero symlinks** anywhere under `drive_c/users/`, and verified all 6 core shell folders (`Desktop`, `Documents`, `Downloads`, `Music`, `Pictures`, `Videos`) under both `crossover/` and `Public/` are real directories (`-d` and `! -L`).
  - `bottle.json`:
    - `"msync" : true`
    - `"avx" : true`
    - `"graphicsBackend" : "auto"`
    - `"metalHUD" : false`
    - `"retina" : false`
    - `"windowsVersion" : "win10"`
    - `"dllOverrides" : { "winemenubuilder.exe" : "d" }`

#### 3b. Steam Install (`OW_RUNTIME="$SNAP" "$OW" steam install`)

- **Timing:** **13.97s** (exit `0`)
- **Phases & Verification:**
  1. **VC++ 2015–2022 x86:** Downloaded from `aka.ms` (`13,953,392` bytes), verified, and silently installed (`/install /quiet /norestart`).
  2. **VC++ 2015–2022 x64:** Downloaded from `aka.ms` (`25,635,768` bytes), verified, and silently installed (`/install /quiet /norestart`).
  3. **SteamSetup.exe:** Downloaded from `cdn.fastly.steamstatic.com` (`2,380,800` bytes), verified Valve Authenticode signature (`sha256: 7d3654531c32d941b8cae81c4137fc542172bfa9635f169cb392f245a0a12bcb`), and silently installed (`/S`, exit `0`).
- **Artifacts Checked:**
  - `drive_c/Program Files (x86)/Steam/steam.exe` created (`4,379,496` bytes; initial `file` output: `PE32 executable (GUI) Intel 80386, for MS Windows`).
  - `drive_c/users/<user>/Temp/` (staging directory created by `SteamManager`) is completely empty; `drive_c/users/crossover/AppData/Local/Temp/` contains only the 6 VC++ setup logs (`dd_vcredist_*.log`) and **no leftover `.exe` installers**.

#### 3c. Steam Launch (`OW_RUNTIME="$SNAP" "$OW" steam launch --debug-channels +owcompat`)

- **CLI Return Timing:** **0.05s** (launched detached PID `14729`, log: `~/Library/Logs/OpenWindow/steam/steam.log`)
- **Self-Update & Process Polling (every 5s up to 240s):**
  - Poll #1 (`0.18s`): `steam.exe=0`, `steamwebhelper=0`
  - Poll #2 (`5.33s`)–#9 (`41.27s`): `steam.exe=1`, `steamwebhelper=0` (Steam downloading/applying self-update)
  - Poll #10 (`46.40s`): **`steam.exe=1`, `steamwebhelper=1`**
  - Waited **15s** extra for the login window to stabilize (**61.46s** total launch-to-stable).
- **`steam.exe` Post-Update Binary Check:**
  - Size updated to `5,830,808` bytes
  - `file` output: `PE32+ executable (GUI) x86-64, for MS Windows` (confirmed 32-bit -> 64-bit self-update completed).

---

### 4. Live Process, Log & CompatDB Inspection

#### Live Processes (`ps -eo pid,ppid,stat,comm,args`)

| PID | PPID | Stat | Process / Command |
| --- | --- | --- | --- |
| `14017` | `1` | `Rs` | `.../.build/runtime-snapshot/lib/wine/../../bin/wineserver` |
| `14067` | `1` | `Ss` | `C:\windows\system32\winedevice.exe` |
| `14142` | `1` | `Ss` | `C:\windows\system32\winedevice.exe` |
| `15984` | `1` | `Rs` | `C:\Program Files (x86)\Steam\steam.exe` |
| `16082` | `1` | `Rs` | `C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.exe ...` |
| `16188` | `1` | `Ss` | `C:\Program Files (x86)\Common Files\Steam\steamservice.exe /RunAsService` |

*(Pre-existing host `ipcserver` PID `91285` and sibling `ow-runtime` test processes were left untouched; Stage 1 Steam processes were left running for user login.)*

#### `ow logs steam --lines 200` & `~/Library/Logs/OpenWindow/steam/`

Log files created in `~/Library/Logs/OpenWindow/steam/`:
- `wineboot.log` (`5,823` B, 178 lines): MoltenVK initialized on `Apple M1 Max` (Metal Shading Language 4.0); expected warning `wine: could not open working directory L"unix\\Users\\<user>\\...\\steam\\", starting in the Windows directory` due to `Z:` removal.
- `vc-redist-x86.log` (`5,663` B, 177 lines) & `vc-redist-x64.log` (`0` B).
- `steam-install.log` (`0` B).
- `steam.log` (`6,544,169` B, 27,975 lines) & `.pids.json` (`209` B, recording initial launcher PID `14729`).
- **`owcompat` trace lines in `steam.log`:**
  - `i386` -> `dxmt`: `Steam.exe`, `steam.exe` (initial 32-bit launcher), `gldriverquery.exe`, `vulkandriverquery.exe`
  - `x86_64` -> `d3dmetal`: `start.exe`, `steam.exe` (post-update 64-bit client), `steamsysinfo.exe`, `steamwebhelper.exe` (all instances), `gldriverquery64.exe`, `vulkandriverquery64.exe`, `explorer.exe`, `conhost.exe`
- **`:err:` lines in `steam.log`:** 22 total, all benign Wine/Steam environment notices (Kerberos `LsaApInitializePackage` x8, WinRT `ToastNotificationManager`/`PenDevice` activation factory notices x3, 2 transient 60s `loader_section` critical-section wait retries during startup, unregistered COM class lookups x5, and 32-bit `gldriverquery.exe` missing `SDL2.dll` while 64-bit `gldriverquery64.exe` succeeded). No crash or blocker.

#### CompatDB (`~/Library/Application Support/OpenWindow/compat/merged.json`)

Verified present (`730` bytes), valid JSON, `schemaVersion: 1`, containing 2 entries (`steam-client` matching `steam.exe`, and `steamwebhelper` matching `steamwebhelper.exe`), both with `avx: true`, `msync: true`, and `dllOverrides: { "winemenubuilder.exe": "d" }`.

---

### 5. Filesystem Footprint Analysis

#### OpenWindow §3 Directories (`ow footprint --json`)

| §3 Root | Size (Bytes) | Contents Observed |
| --- | ---: | --- |
| `~/Library/Application Support/OpenWindow` | `3,150,895,650` | `Bottles/steam/`, `Components/d3dmetal/3.0/`, `compat/merged.json` |
| `~/Library/Caches/OpenWindow` | `127,473,960` | `wine/wine-mono-10.4.1-x86.msi`, `downloads/{vc_redist.x86.exe,vc_redist.x64.exe,SteamSetup.exe}` |
| `~/Library/Logs/OpenWindow` | `6,555,864` | `steam/{.pids.json,wineboot.log,vc-redist-x86.log,vc-redist-x64.log,steam-install.log,steam.log}` |
| **Total** | **`3,284,925,474`** | |

#### Isolated Footprint Check (`./scripts/footprint-check.sh --ow "$OW"`)

- **Result:** **`PASS`** (exit `0`)
- Verified `23 touched path(s)` strictly within §3 during bottle workflow, and confirmed `ow uninstall --all --yes` removed all three OpenWindow §3 directories (`3 touched path(s)` strictly within §3).

#### Live-Home Footprint Check (`./scripts/footprint-check.sh --live-home`)

- **Result:** Exit `1` (`2,336` paths newer than `$MARKER` outside §3), categorized as follows:
  - **Zero Wine / Steam Prefix Leaks:** No `~/.wine`, `~/.cache`, `~/.local`, `~/Desktop` shortcuts, or CrossOver app/user-data touches (`~/Library/Application Support/CrossOver` and `/Applications/CrossOver.app` untouched).
  - **`ow` (`URLSession.shared`) macOS Foundation Side Effect (8 paths):**
    - `~/Library/Caches/ow/{Cache.db,Cache.db-shm,Cache.db-wal}`
    - `~/Library/HTTPStorages/ow/{httpstorages.sqlite,httpstorages.sqlite-shm,httpstorages.sqlite-wal}`
    - Triggered by `URLSession.shared` inside `SteamManager` during installer downloads (non-Wine/non-Steam Foundation cache; left behind outside §3).
  - **Unrelated Host / Sibling Workspace Activity (`2,328` paths):**
    - `1,955` paths in sibling `<workspaces>/ow-runtime` (concurrent runtime test/build activity)
    - `68` paths in `~/Library/Application Support/orca` (Orca / Antigravity session & logs)
    - `305` macOS daemon/app background paths (`Biome`, `CoreSpotlight`, `Google/Chrome`, `Google/DriveFS`, `Dropbox`, `CloudDocs`, `DuetExpertCenter`, `IdentityServices`, `Daemon Containers`, `Preferences`, `Weather`, `.codex`, `.claude`, etc.)

#### `DARWIN_USER_CACHE_DIR/d3dm` (`/var/folders/m1/xbrkmh5d1ld7khl6yp4422v40000gp/C/d3dm`)

- `./scripts/footprint-check.sh --live-home` detected `12` path(s) newer than `$MARKER`:
  - **10 paths from Stage 1 `steamwebhelper.exe` (D3DMetal shader cache):**
    - `steamwebhelper.exe/shaders.cache`
    - `steamwebhelper.exe/shaders.cache/MTLGPUFamilyApple7_0/{bytecode_cache.bin,rootsignature_cache.bin,stage_cache.bin,pipeline_cache.bin,version.bin}`
    - `steamwebhelper.exe/shaders.cache/16777235_530/{functions.data,functions.list}`
  - **2 paths from concurrent/pre-existing `d3d-x86_64.exe` activity:**
    - `d3d-x86_64.exe/shaders.cache/16777235_530` and `functions.list`
- Pre-existing `OAC-Win64-Shipping.exe`, `steam.exe/shaders.cache`, and `steamsysinfo.exe/shaders.cache` directories remain present.

---

## Stage 2 — Game Launch (Pending User Login)

*(Pending user sign-in to the running Windows Steam client and game installation/launch verification.)*
