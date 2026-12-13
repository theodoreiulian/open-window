# Steam black window and sign-in connection

Windows Steam ran in the Open Window `steam` bottle, but every Steam window was a
solid black rectangle. The first one seen was "Sign in to Steam" (700x440). Plain
GDI programs such as `notepad.exe` drew correctly in the same bottle. The same
Steam build rendered correctly in CrossOver 26.3 on the same Mac.

Investigated 2026-12-08 on an M1 Max with macOS 27.0.1. The runtime snapshot was
Wine 26.3.0 from `ow-runtime` with D3DMetal 3.0 imported, and Steam build
1794536281 with CEF/Chromium 126.0.6478.183.

## Root cause

Steam starts `steamwebhelper.exe` (CEF) itself. Without extra switches, Chromium
runs its display compositor (viz) in a separate `--type=gpu-process`. That process
draws each frame into the HWND owned by the browser process, either through GDI
(`GetDC` + `BitBlt`) in software mode or through a D3D swap chain. Wine's
`win32u` and Mac driver keep window surfaces per process. Drawing to another
process's window goes to a dummy surface, so nothing reaches the Cocoa window.
The browser process's own surface stays empty, which shows as black or
transparent.

CrossOver does not fix this in Wine. Its `cxcompatdb.so` applies a rule named
"Hack 13322" (type `append_cmd_line`) to every `steamwebhelper.exe` process,
including the ones Steam creates with `CreateProcess`. The rule appends:

```
--no-sandbox --in-process-gpu --disable-gpu
```

With `--in-process-gpu`, viz runs in the browser process, which owns the window.
With `--disable-gpu`, Chromium composites in software through SwiftShader. Its
children then show `--use-angle=swiftshader-webgl --use-gl=angle`, and
`webhelper_gpu.txt` reports "Disabling GPU acceleration: Disabled/CommandLine".

Steam's launch options cannot give this result. `steamclient64.dll` lists every
`-cef-*` option, and none maps to `--in-process-gpu`. Steam passes no
command-line pass-through to the helper.

## Fix

* **Runtime.** `runtime/owcompat/owcompat.c`, which builds `cxcompatdb.so`,
  reads a new `appendArguments` array from the matching compat entry. It does
  **not** patch the Wine tree. It appends those arguments to
  `PEB->ProcessParameters->CommandLine` after Wine builds the process
  parameters and before any PE code reads them, and also updates the 32-bit
  copy for i386 (WoW64) processes. An argument already present as a whole
  token is not repeated. The trace is `WINEDEBUG=+owcompat` with
  `command line L"..."`. `runtime/BACKENDS.md` documents the field.
* **OpenWindowKit.** `CompatEntry.appendArguments` is decoded, merged and
  written to the bottle's merged database (`compat/merged/<bottle>.json` since the
  per-bottle split; `compat/merged.json` before). A per-game entry for an executable keeps the
  database's `appendArguments`, because the hook applies only the first matching
  entry. The bundled `compatdb.json` gives `steamwebhelper.exe` the same three
  arguments CrossOver uses.

The runtime part ships in `runtime/owcompat/owcompat.c`; `runtime/assemble.sh`
builds it into `cxcompatdb.so`.

## Experiments

Each run restarted Steam fully (`ow kill steam` or `wineserver -k`). Verdicts
come from `screencapture -x -o -l <CGWindowID>` of the "Sign in to Steam"
window, analysed per pixel.

| # | Setup | Result |
|---|---|---|
| 1 | Our bottle, our runtime, `steamwebhelper` on D3DMetal (auto), GPU on | CEF GPU process crashed 3 times (0xC0000005), and Steam shut the UI down ("Triggering shutdown due to GPU process restarts") |
| 2 | All `steamwebhelper` forced to wined3d (perGame) | No crash, but ANGLE reached only feature level 9_3. Window **black** |
| 3 | Run 2 plus `-cef-disable-gpu -cef-disable-gpu-compositing` | **Black** |
| 4 | Run 3 plus `-no-cef-sandbox` | **Black** |
| 5 | D3DMetal (auto) with `-no-cef-sandbox -cef-disable-gpu` | **Black**. Pixel analysis: 1400x880 capture, 2 colours. Alpha 0 everywhere except an opaque black block at x 414–700 pt, y 194–440 pt. A separate `--type=gpu-process` was running (PID 47439, its own 500x500 Wine window) |
| 6 | Log comparison | CrossOver's helper command line ended with `--no-sandbox --in-proces…`, and its children carried `--use-angle=swiftshader-webgl --use-gl=angle`. Ours had a separate GPU process in every run. CrossOver's `steam.exe` was started with no arguments, so something below Steam appended the switches. `strings` on CrossOver's `cxcompatdb.so` shows an `append_cmd_line` hack type ("HACK: appending command line", "final command line: %s") |
| 7 | APFS clone of CrossOver's Steam bottle (saved login removed) on CrossOver's Wine, run directly through `bin/wineloader` with the launcher environment and `WINEDEBUG=+cxcompatdb` | **Renders** (full sign-in form and QR code, 852 colours). Trace: `applying hack L"Hack 13322": will append L"--no-sandbox --in-process-gpu --disable-gpu"` for the browser, the renderer and all four utility helpers |
| 8 | Our bottle, runtime clone with the patched `cxcompatdb.so`, `ow` from this branch, no Steam arguments | See the verdict below |

Experiment 7 already showed which observable difference matters: the command-line
rule in CrossOver's runtime. The CrossOver bottle has extra INF keys, a `Z:` drive
and other differences. Experiment 8 runs the same Steam with only the argument
change, which isolates the cause better than swapping whole bottles.

### Verdict of experiment 8: renders

The run used `OW_RUNTIME=<worktree>/.build/runtime-steamui`, an APFS clone of
the `ow-app` runtime snapshot with only `cxcompatdb.so` rebuilt from the patched
`owcompat.c`. The command was `ow steam launch --debug-channels +owcompat`.
`merged.json` carried the three `appendArguments` for `steamwebhelper`.
`+owcompat` traced the appended command line for the browser, renderer and
utility helpers, and no `--type=gpu-process` was started. The children carried
`--use-angle=swiftshader-webgl --use-gl=angle`, as in CrossOver.

The "Sign in to Steam" window (CGWindowID 35596, owned by the browser
`steamwebhelper.exe`) rendered the full form: logo, account and password fields,
"Remember me", the Sign in button and the QR panel. Pixel analysis found 1828
colours, fully opaque. The brightness grid matched CrossOver's capture from
experiment 7 to within a few levels per cell. A second capture 20 s later showed
the text cursor in the account field, so the window updates live.

Screenshots are kept locally (gitignored) in `.build/bisect/shots/`:
`run5-black.png`, `run7-crossover.png`, `run8-fixed.png` and `run16-connected-qr.png`.

## Second blocker: Steam never connects (sign-in impossible)

Once the window rendered, the QR panel kept spinning and Steam never reached its
CM servers. `connection_log.txt` repeated `EConnect called - scheduling
connection for 50ms from now` about 15 times per second, and
`CCMInterface::YieldingConnect` never ran. In CrossOver and in our earlier
black-window sessions, `YieldingConnect` ran in the same second as the UI's
"UI Request: connect".

| # | Setup | Result |
|---|---|---|
| 9 | Our bottle, patched runtime clone (experiment 8), no arguments; three relaunches, one with `-cef-disable-gpu` | Stuck all three times: `EConnect` loop, no CM connection |
| 10 | APFS clone of our bottle on CrossOver's Wine | Connects, QR loads. So the bottle is fine and the cause is in the runtime |
| 11 | `steamclient64.dll`: code reference of the log string | `EConnect` schedules a retry while a global object reports state 10 ("pending"). On first call the predicate sets state 10 and calls `tier0 CThread::Start`; the thread must finish before Steam connects |
| 12 | `sample` of the stuck `steam.exe` | Thread `MachineIDInfoThread` spends all its time in `NtQueryDirectoryObject` → `wine_server_call` |
| 13 | `winedbg` backtrace of that thread, plus `+wbemprox` | WMI `SELECT * FROM Win32_DiskPartition` → `fill_diskpartition` → `kernelbase!GetLogicalDrives` never returns |
| 14 | `dirprobe.exe` (llvm-mingw test enumerating `\??` with `single_entry=TRUE, restart=FALSE`) | Our runtime returns the same first entry forever (`ctx` stays 1). CrossOver's runtime does the same for this clang-built probe, but its own `GetLogicalDrives()` works |
| 15 | Disassembly | Our `kernelbase.dll` (clang 23.1.7) stores `restart` with `movb $0x0, 0x20(%rsp)`. CrossOver's (GCC 13.2.0) uses `movl $0x0, 0x20(%rsp)`. The Unix `NtQueryDirectoryObject` (Apple clang, SysV) tests it with `testl %r8d, %r8d`. Stale upper bytes in the stack slot read as `restart=TRUE` |
| 16 | `runtime/patches/wine-syscall-narrow-args.patch` applied: `ntdll.so` and `win32u.so` relinked from a clone of the ow-runtime build tree into `.build/runtime-steamui` | `dirprobe`: 42 entries, `STATUS_NO_MORE_ENTRIES` in 13 ms, `GetLogicalDrives()=0x4`. Steam: `YieldingConnect` 9 s after the connectivity test, `ConnectionCompleted()`, no `EConnect` loop. The sign-in window shows a live QR code |

### Root cause

This is an ABI mismatch between our two compilers. PE modules built by
llvm-mingw clang pass `BOOLEAN`/`BYTE`/`WORD`/`WCHAR` arguments without
extending them, which the Win64 ABI allows. Wine's Unix syscall implementations,
built by Apple clang for SysV, assume the caller zero-extended them to 32 bits.
CrossOver avoids this because its PE side is built with GCC. 46 x86_64 syscalls
are exposed, including `NtWaitForSingleObject`/`NtWaitForMultipleObjects`
(`alertable`), `NtQueryDirectoryFile` (`restart_scan`), `NtDelayExecution` and
`NtUserSetLayeredWindowAttributes` (`alpha`).

### Fix

`runtime/patches/wine-syscall-narrow-args.patch` (a normal Wine patch,
applied by `build-wine.sh`). It adds wrappers that take full-width parameters
and cast them down, and points the affected slots of the ntdll and win32u Unix
syscall tables at them. `runtime/patches/tools/gen-syscall-narrow-args.py`
regenerates it from the Wine source. The alternative is to build the PE side
with mingw-w64 GCC, as CrossOver does. That needs a new toolchain and a full
rebuild, so it was not done here.

## Not covered

* The full bottle-swap bisect was not needed. Experiment 7 identified the
  runtime rule, and experiment 8 changed only that rule on our own bottle.
  Running our bottle on CrossOver's Wine and CrossOver's bottle on our runtime
  remain available as cross-checks: `cp -cR` the bottle into `.build/`, then run
  `bin/wineloader` with the launcher environment.
* Chromium's GPU paths (D3DMetal, DXMT, wined3d) are not used for the Steam UI,
  just as in CrossOver. Making cross-process window drawing work in `winemac.drv`
  would allow an out-of-process GPU. That is a larger Wine change.
