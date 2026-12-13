# Steep: Ubisoft Connect crash, then a dbghelp crash

Steep (Steam app 460920, Ubisoft, D3D11, x86_64 `Steep.exe`) did not start in the
Open Window `steam` bottle. Pressing Play showed the Ubisoft logo in the Dock
for a moment, then everything quit. Two independent runtime bugs were found and fixed.
Steep now reaches the game world and renders through D3DMetal.

Investigated 2026-12-09 on an M1 Max with macOS 27.0.1. The runtime was CodeWeavers
Wine 26.3.0 with the Open Window patches and D3DMetal 3.0 imported. Ubisoft Connect was
version 175.2.13423 (built Nov 8 2026) and Steam build 1794536281.

## Symptom

* Steam's `gameprocess_log.txt`: `Steep.exe -uplay_steam_mode` starts
  `UbisoftGameLauncher.exe`, which exits with code 1 after about 34 s. Steep exits with
  code 42.
* Ubisoft Connect's `launcher_log.txt` stops after `Gamestarter must be initialized
  before game can be launched`. `client_crash_reporter.txt` shows `UplayCrashReporter`
  starting, and `crashes/` stays empty.
* The Wine log has `err:seh:NtRaiseException Unhandled exception code c0000409 flags 1
  addr 0x1302623` from a 32-bit process, just after the same thread logged
  `secur32:get_cipher_algid unknown algorithm 23` (ChaCha20-Poly1305).

## Root causes

1. **Ubisoft Connect (`upc.exe`) needs Windows' `icu.dll`.** Its MSVC C++ library
   implements `std::chrono` time zones on top of `System32\icu.dll`, which Windows 10
   1903 and later ship. It loads the DLL with `LoadLibraryExW(L"icu.dll", NULL,
   LOAD_LIBRARY_SEARCH_SYSTEM32)` and throws `std::system_error` when that fails.
   Wine has no `icu.dll` ([Wine bug 53354](https://bugs.winehq.org/show_bug.cgi?id=53354)),
   and neither does CrossOver 26.3. Nothing catches the exception, so `upc.exe` runs its
   crash reporter and then ends with a fail-fast (`c0000409`). The game launcher waiting
   for it exits with code 1, and Steep exits with code 42.
2. **Wine's `dbghelp` crashed on our DWARF.** Once Ubisoft Connect worked, Ubisoft
   Connect started a second `Steep.exe`, which initialises symbol handling at startup.
   Wine's `dbghelp` then parses the DWARF of every loaded module. Our PE modules are built
   by clang and keep their DWARF. CrossOver strips its own. After 2 s of parsing on the
   main thread, `dbghelp` divided by zero evaluating a `DW_OP_div` location expression
   (`dlls/dbghelp/dwarf.c:1035`, `compute_location`). Wine showed "Steep encountered a
   serious error".

## Fixes

* **`runtime/patches/wine-icu.patch`** adds `dlls/icu` to Wine: `icu.dll` for i386 and
  x86_64 with the 14 ICU functions the MSVC library resolves, and `icu.so`, which calls
  the same functions in macOS's `/usr/lib/libicucore.A.dylib`. The module loads only in
  processes whose native environment has `OPENWINDOW_ICU=1`. Elsewhere `DllMain` fails
  and programs see no `icu.dll`, as before. This matters because .NET 5 and later probe
  the same file and abort on missing ICU symbols. `runtime/BACKENDS.md` describes the
  module.
* **`compatdb.json`** gets the rule `ubisoft-connect-icu`: `upc.exe` gets
  `env: {"OPENWINDOW_ICU": "1"}`.
* **`CompatDB.mergedForRuntime`**: a per-game entry now inherits the database's `env`
  for its executable, with its own values winning. The runtime hook applies only the
  first entry matching an executable, and per-game entries come first. A per-game
  setting on `upc.exe` used to drop the ICU rule. Per-game entries already kept the
  database's `appendArguments` for the same reason.
* **`runtime/assemble.sh`** strips DWARF from every shipped PE module
  (`llvm-strip --strip-debug`), as CrossOver does. The build tree keeps it. The PE
  modules shrink from 954 MB to 341 MB.

Existing bottles receive `icu.dll` and the stripped modules in `system32` and `syswow64`
at the prefix update that Wine runs when the runtime's `wine.inf` changes. Every runtime
assembly changes it. The loader does need the `system32` copy: without it,
`LoadLibraryExW` with `LOAD_LIBRARY_SEARCH_SYSTEM32` returns error 126 even though the
builtin exists in the runtime.

## Tests

* `runtime/tests/icu.c` (smoke test `icu-enabled-{x86_64,i686}` and
  `icu-disabled-{x86_64,i686}`) replays the MSVC library's calls. It loads `icu.dll`
  with `LOAD_LIBRARY_SEARCH_SYSTEM32` and resolves all 14 functions. It enumerates every
  zone and checks each canonical ID, and that `US/Eastern` links to `America/New_York`.
  It reads the current zone. For Europe/Paris in winter and summer 2024, America/New_York
  and UTC it checks offsets, DST, the previous and next transitions to the millisecond,
  and the abbreviation. Without the compatibility rule it expects `LoadLibraryExW` to
  fail. Both architectures pass in a fresh prefix: 638 zones, tzdata 2026f, current zone
  Europe/Paris, abbreviations GMT+1, GMT+2, EST and UTC. The disabled case reports error 1114.
* `wine-icu.patch` applies to the ow-runtime Wine source with the other patches. In a
  clone of that build tree, Wine's `configure` and makedep generate the `dlls/icu` rules,
  and `make dlls/icu/all` builds both `icu.dll` files and `icu.so` with no warnings.
  The full runtime rebuild and the smoke test itself have not been run on this branch.
* Smoke test `pe-no-dwarf` fails if a shipped `lib/wine/*-windows/*.dll` still has
  `.debug_` sections.
* `CompatDBTests.testUbisoftConnectEnablesICUAndPerGameEntriesKeepDatabaseEnv` checks
  the bundled rule, and that a per-game `upc.exe` entry keeps `OPENWINDOW_ICU` under its
  own env and Metal HUD values. It also checks that other executables do not get it.

## Experiments

Each run restarted Steam with `ow kill steam`, `ow steam launch --debug-channels ...` and
`ow steam run 460920`. Logs and screenshots are kept locally (gitignored) in
`.build/steep/`.

| # | Setup | Result |
|---|---|---|
| 0 | Logs from the session before this investigation (older `ow`, legacy `compat/merged.json`) | Two `c0000409` at `0x1302623`, thread unattributed. `upc.exe`, `UplayService.exe`, `UplayCrashReporter.exe` and `UbisoftExtension.exe` all span that address from `0x400000`. Their code is packed (`.ubx2` sections), so static disassembly shows nothing useful |
| 1 | Current `ow` (per-bottle compat file with the `UplayWebCore.exe` rule), runtime-test, `+pid,+timestamp,+seh,+loaddll,+process,+owcompat` | `+pid` attributes the fail-fast to `upc.exe`. Its thread throws a C++ exception (`e06d7363`) 4 s after a TLS handshake. `UplayCrashReporter` starts from the unhandled-exception filter, and the unwind ends in `c0000409` 8 s later. Separately, one CEF NetworkService process (`UplayWebCore.exe`) faulted in Wine's i386 `GetAdaptersAddresses` (NULL TEB pointer read at `iphlpapi+0x5056`). It did not recur in later runs, and the Steam launch does not depend on it |
| 2 | `ehpeek.exe` (local probe calling `ReadProcessMemory`), run in the bottle while the crash reporter held `upc.exe` in its unhandled-exception filter. It read the thrown object and its `ThrowInfo` | Types `std::system_error`, `std::_System_error`, `std::runtime_error` and `std::exception`. Error code `0x7e` (`ERROR_MOD_NOT_FOUND`), message "Module not found." |
| 3 | `+module` instead of `+seh` | 5 ms before launching the crash reporter, the same thread logs `load_dll looking for L"icu.dll" in L"C:\windows\system32\"` and then `Failed to load module L"icu.dll"; status=c0000135`. This is the MSVC `std::chrono` time zone path (`stl/src/tzdb.cpp`) |
| 4 | ChaCha20 check: `gnutls_priority_cipher_list` for `NORMAL:%LATEST_RECORD_VERSION` in our `libgnutls.30.dylib` and CrossOver's | Identical order (AES-256-GCM, then CHACHA20-POLY1305, ...), so the server's choice would be the same in CrossOver. Red herring |
| 5 | Prototype `icu.dll` and `icu.so`, built out of tree against the ow-runtime build tree, in a fresh prefix | `tests/icu.c` passes on i386 and x86_64. Disabled: error 1114. With the `system32` and `syswow64` copies deleted, enabled loading fails with 126 |
| 6 | Steam bottle, runtime clone with `icu.dll`, `wine.inf` touched to trigger the prefix update, `ow` from this branch | `wineboot -u` installed `icu.dll`. `upc.exe` loads it and keeps running, with no crash reporter. Ubisoft Connect then starts `Steep.exe` (D3DMetal, per `+owcompat`). After 10 s: "Unhandled division by zero at address 00006FFFEA21F1C7", which `llvm-symbolizer` puts in `dbghelp` `compute_location` (`dwarf.c:1035`, `DW_OP_div`). 1650 `dbghelp_dwarf` warnings precede it |
| 7 | Same runtime with every PE module in `lib/wine/*-windows` stripped (`llvm-strip --strip-debug`; CrossOver's modules have no `.debug_` sections) | Steep runs. It shows its splash, switches to fullscreen at 1512x982 pt and reaches the game world: skier on the slope, HUD, "Change Sport", "Binoculars", "Time of day". `dbghelp` loads with no DWARF warnings. Screenshot `.build/steep/shots/display.png` |

### Not done

* The plan's bisect (a clone of the bottle on CrossOver's Wine) was not needed. Experiments 2
  and 3 read the failing call and the exception directly. CrossOver 26.3 has no
  `icu.dll` either, so this Ubisoft Connect build likely fails there as well. The second
  bug comes from a property that can be compared on disk: CrossOver ships PE modules
  without DWARF.
* `dbghelp`'s division itself is not patched. A program that loads a third-party DLL
  carrying such DWARF could still hit it, in CrossOver too. Guarding `DW_OP_div` and
  `DW_OP_mod` against a zero divisor in `compute_location` would be a small Wine patch.
* The `UplayWebCore.exe` rule (`--in-process-gpu` and related switches) does not affect
  Ubisoft Connect. Its CEF browser process is `upc.exe`, which still starts
  `UplayWebCore.exe --type=gpu-process`. Moving the switches to `upc.exe` is untested,
  and Steep does not need the Ubisoft Connect window.
* Wine's `dns_info_alloc` (`iphlpapi_main.c`) calls `DnsQueryConfig` with an
  uninitialised `size` for its 0xE0-byte stack buffer. With this Mac's two resolvers it
  cannot overflow. It is the only stack buffer near the NULL slot from experiment 1, so
  this remains a suspect if that fault returns.
