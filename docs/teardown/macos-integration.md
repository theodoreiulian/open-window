# macOS integration

## Wine's Mac driver

The installed Windows entry is `R/lib/wine/x86_64-windows/winemac.drv` and the paired Unix module is `R/lib/wine/x86_64-unix/winemac.so`. Wine binds the Unix companion through its builtin lookup and Unix-call interface. On macOS Wine's loader enters a Core Foundation run loop on the original thread and starts the Wine thread from a run-loop source. The driver dispatches Cocoa work to the main thread. See `S/wine/dlls/ntdll/unix/{loader.c:1595–1632,2348–2454,2635–2646,virtual.c:838–885}` and `dlls/winemac.drv`.

| Feature | Behavior and evidence |
| --- | --- |
| Retina | `HKCU\Software\Wine\Mac Driver\RetinaMode` is read at prefix scope, explicitly bypassing the app-specific key, and defaults off in source. The driver doubles advertised pixel dimensions for the original display mode and updates Cocoa view scale, GL backing and layer properties when retina state changes. See `S/wine/dlls/winemac.drv/macdrv_main.c:61,286–312,392–397`, `display.c:700–723,879–895`, `cocoa_window.m:728–744` and `cocoa_app.m:2416–2426`. CodeWeavers describes the corresponding High Resolution Mode as reporting 192 DPI. [CrossOver graphics settings](https://support.codeweavers.com/en_US/miscellanous/advanced-settings-in-crossover-mac-26) |
| Fullscreen | Wine has both Windows fullscreen/display-level handling and AppKit native fullscreen. `CaptureDisplaysForFullscreen` can capture displays while an active Wine window is fullscreen and release them when appropriate. The native Window-menu command dispatches `toggleFullScreen:` (Control–Option–Command–F), which is blocked for disabled or maximized Wine windows. See `macdrv_main.c:326–327`, `cocoa_app.m:390–414,817–844` and `cocoa_window.m:2727–2731`. |
| Cursor capture | The Mac Wine user driver implements `ClipCursor`. It uses Cocoa window confinement on macOS 10.13+ where available/enabled, or a CoreGraphics event-tap implementation. The per-app/global settings include `UseConfinementCursorClipping` and `CursorClippingLocksWindows`. Window/focus changes can release the clip. See `macdrv_main.c:368–372`, `mouse.c:658–715`, `cocoa_cursorclipping.m:23–61,114–387,425–510`, `cocoa_app.m:1330–1339` and `window.c:1890–1905`. |
| Menu bar and Dock | Wine's AppKit process activates as a regular foreground app, with a specific blacklist exception in the source. It builds Application and Window menus and can supply a Mac Edit menu. Edit actions can use Windows messages or synthetic key equivalents based on `EditMenu`. The loader's renamed executable and in-memory bundle name supply identifying labels. See `cocoa_app.m:295–417`, `macdrv_main.c:335–346`, `S/wine/loader/main.c:182–254`, and [launch pipeline](launch-pipeline.md#preloader-and-dock-naming). |
| Game Mode | Apple's documented eligibility is Apple Silicon, macOS 14+, and use of the native macOS fullscreen mode by a supported game. The open driver contains native fullscreen support and an App Nap activity (a separate mechanism). The main app plist, the resident loader plist and the Wine driver source did not establish a CrossOver Game Mode switch or entitlement. Game Mode activation for a hosted title is unverified. See `A/Info.plist`, `cocoa_app.m:328–336,398–403` and [open questions](OPEN_QUESTIONS.md). [Apple Game Mode documentation](https://support.apple.com/en-la/105118) |
| Metal surfaces | CrossOver's open Mac driver has D3DMetal callbacks for translating an HWND to Cocoa/window data, creating a Metal view/device, returning a Metal layer and dispatching to the main thread. It also manages a D3DMetal client surface for the window. See `S/wine/dlls/winemac.drv/d3dmetal.c:35–90,100–207` and `d3dmetal_objc.m:33–83`. |

## Bundle and signing

- `A/Info.plist` identifies `com.codeweavers.CrossOver` and `A/MacOS/CrossOver` is universal arm64/x86-64. `A/Frameworks` contains Python and Sparkle. `A/Resources` contains localized resources and nibs. Wine and supporting libraries live under `A/SharedSupport/CrossOver`. There `bin` is a symlink to `CrossOver-Hosted Application`, containing the launcher and server. See `plutil -p A/Info.plist`, `file A/MacOS/CrossOver` and the directory entries.
- The resident `R/lib/wine/x86_64-unix/wine` embeds its own Info.plist in `__TEXT,__info_plist` at file offset `0x1b73`. It defaults to `CrossOver-Hosted Application` with `LSUIElement=1`. The app name and activation code above explain how Wine can bring a hosted process to the Dock and menu bar on demand. See `S/wine/loader/wine_info.plist.in:9–28` and the installed segment.
- `codesign -dv` and `codesign -d --entitlements -` show Hardened Runtime and team ID `9C6B7X7Z8E` for both the GUI and `R/bin/wineloader`. The latter is thin x86-64, ID `com.codeweavers.CrossOver.wineloader`, with no bound Info.plist. `R/bin/wineserver` has the same entitlement list as `wineloader` in the installed bundle.

| Entitlement set to true | GUI | wineloader |
| --- | :---: | :---: |
| `com.apple.security.automation.apple-events` | Yes | |
| `com.apple.security.cs.allow-unsigned-executable-memory` | Yes | Yes |
| `com.apple.security.cs.disable-executable-page-protection` | | Yes |
| `com.apple.security.cs.disable-library-validation` | | Yes |
| `com.apple.security.device.audio-input` | Yes | Yes |
| `com.apple.security.device.camera` | Yes | Yes |

## Process tree

The CrossOver guide documents selecting the bottle and launching a program through Run Command. The static path implies the following sequence. [CrossOver Mac user guide](https://support.codeweavers.com/crossover-mac-user-guide?kb_language=en_US) `exec` can replace the launcher image in the same PID. Wineserver can outlive its first client, and a successful alternate-loader handoff can change native parentage. The Windows process relationship and macOS PPID tree should be observed independently. See `R/bin/wine:1238–1247` and `S/wine/dlls/ntdll/unix/{loader.c:707–750,process.c:850–953}`.

```text
CrossOver GUI
  [inferred GUI invocation] script / hosted launcher
    [exec] x86-64 wineloader
    [exec] resident Wine loader hosting winewrapper.exe
      Windows target in another Wine process
        Steam helpers and game processes, if launched by the target
    wineserver for the bottle, started or reused separately
```

During Steam dependency installation on 2026-12-08 16:26 UTC, `ps -axo pid,ppid,comm` showed the main GUI (PID 29738), with `winewrapper.exe` (36583) directly parented to it. `wineserver` (35482), `services.exe` (35537) and `explorer.exe` (36971) showed PPID 1. `lsof -a -d txt -p 36583` showed the resident Wine loader, Windows wrapper PE, ntdll, cxcompatdb and winelib in the wrapper process, plus an `ntdll.so.aot` mapping under macOS's Rosetta cache `/private/var/db/oah/`. At 16:31 UTC the relaunched Steam client (66292) and CEF helper (66496) both showed PPID 1. `vmmap -summary 66292` reported `X86-64 (translated)` and the resident `R/lib/wine/x86_64-unix/wine` path. See [open questions](OPEN_QUESTIONS.md) for what still needs the DX11 fixture.
