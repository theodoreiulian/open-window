# Bottles and the Win10 64-bit template

Paths use the aliases in [README](README.md). In this document `T` means `R/share/crossover/bottle_templates/win10_64` and `B` means `R/share/crossover/bottle_data`.

## Creation

1. `cxbottle` chooses a new private prefix under the configured bottle search path (default `U/Bottles`), rejects an existing directory, creates and locks it, and exports its real path as `WINEPREFIX`. It calls the selected template's `setup --create`. Managed mode supplies `wineprefixcreate` as updater and the template can snapshot it. See `R/bin/cxbottle:528–544,595–650`, `R/lib/perl/CXBottle.pm:47–51,101–165`, and `T/setup:57–85,98–145`.
2. The template derives `cxbottle.conf` from the installed baseline and adds ID, timestamp, encoding, template, architecture `win64`, optional description/updater and menu/association policy. Fresh bottles start with menu and association modes set to `ignore`. It seeds a minimal `system.reg` with the Wine registry format header and architecture so concurrent readers can detect the bottle before wineserver flushes its registry. See `T/CXBT_win10_64.pm:8–13,186–220` and `B/cxbottle.conf:110–121`.
3. It runs `setupapi.dll,InstallHinfSection` for `Win10Install` in `crossover.inf`, through builtin `rundll32.exe` first in the regular architecture and then i386 when available. Starting Wine also triggers Wine's normal prefix bootstrap as needed. For registration the template requests builtin `advpack`, `atl`, `oleaut32`, `rpcrt4`, `iexplore.exe` and `shdocvw`. On upgrade it checks the latter's placeholder signature and disables that temporary override's DLL when it finds a real `shdocvw`. These are temporary overrides for setup. See `T/CXBT_win10_64.pm:101–178` and `S/wine/dlls/ntdll/unix/env.c:1541–1598,1908–1910`.
4. The INF sets Windows 10 Pro version fields (10.0, build 19045, UBR 5796 and the legacy string 6.3), installs a bundled catalog and notification sound, registers `actxprxy.dll`, configures ODBC and root-desktop defaults for several builtin tools, and cleans obsolete settings/files. Its persistent DLL policy includes NT builtin MSI/RPC/OLE/WinINet, native-then-builtin choices for selected IE/media/network modules, and wrapper-specific builtin crypto DLLs. Its font replacement registry maps Arial to Bitstream Vera Sans and provides Japanese, Chinese, Korean and other substitutions. Bundled Wine fonts are in `R/share/wine/fonts` and registered by Wine's `loader/wine.inf.in`. Supplemental Microsoft and Asian fonts in the Steam recipe are a distinct install step. See `B/crossover.inf:295–327,374–409,412–510,540–617` and [Steam](steam.md).
5. The template creates the `y:` mapping, conditionally sets Outlook shell-execute extension restrictions from bottle defaults, waits for wineserver shutdown after its registry step, then runs the create hooks. See `T/CXBT_win10_64.pm:222–261`.

### Drive mappings and shell folders

| Path | Fresh template behavior | Evidence |
| --- | --- | --- |
| `dosdevices/c:` | Wine creates a symlink to `../drive_c` when it first creates `dosdevices` | `S/wine/dlls/ntdll/unix/server.c:1324–1358` |
| `dosdevices/z:` | Wine creates a symlink to `/` at the same time. The template create path has no removal step | Same source, `T/CXBT_win10_64.pm:186–261` |
| `dosdevices/y:` | The template explicitly recreates a symlink to `$HOME` or to the effective user's home from passwd | `T/CXBT_win10_64.pm:222–229` |
| Desktop | Wine makes a real prefix Desktop directory and a child link named `My Mac Desktop` on Darwin. `CX_DIRECT_DESKTOP` switches to linking the Desktop itself | `S/wine/dlls/shell32/shellpath.c:2809–2875` |
| Documents, Pictures, Videos, Music, Downloads, Templates | Wine attempts to link to XDG-configured paths when available, otherwise to the corresponding home directories. The Darwin Videos fallback is `$HOME/Movies`. The mount manager resolves the target and falls back to a real prefix directory if the link cannot be made | `S/wine/dlls/shell32/shellpath.c:2774–2799,2860–2891,3071–3096` and `dlls/mountmgr.sys/unixlib.c:510–571` |

The user-created Steam bottle confirmed all three drive mappings. It also had a real Desktop with the host Desktop link inside and symlinks for Documents, Downloads, Music, Pictures and Videos to the corresponding host locations. Templates was not among the links found in the initial profile scan. See `U/Bottles/Steam/dosdevices` and `drive_c/users/crossover`, inspected 2026-12-08 16:26 UTC. Open Window's contract requires precreating its own `dosdevices` and C drive or changing the open bootstrap so the root link is never created. It also requires a prefix-local Desktop and shell folders and an explicit opt-in directory map. See `ARCHITECTURE.md` §§3 and 6.

## Configuration and locking

| Config key | What consumes it |
| --- | --- |
| `[Bottle] Template`, `WineArch`, `Timestamp`, `Version` | Template/setup choice, library architecture, upgrade trigger, migration source version. The installed template baseline version is `26.3.0.39832` |
| `BottleID`, `Description`, `Encoding` | Stable identity, display metadata and filename encoding bookkeeping |
| `Updater`, `ManagedLinkType`, `[ManagedUpdatePolicy]` | Managed prefix stubs, update/link/copy policy for files, and per-value registry merge policy |
| `MenuMode`, `AssocMode`, `MenuRoot`, `MenuStrip`, `AllowUntrusted` | Menu/association handling and file launch policy |
| `[Wine] BinPath`, `LibPath`, `DllPath`, `LDPreload`, `LDAssumeKernel` | Launcher runtime discovery and legacy environment controls |
| `[EnvironmentVariables]` | Arbitrary expanded per-bottle settings, including `CX_GRAPHICS_BACKEND` and `WINEMSYNC` |

During the Steam recipe, `U/Bottles/Steam/cxbottle.conf:111–131,325–327` showed `Template=win10_64`, `WineArch=win64`, `MenuMode=install`, `AssocMode=install`, and `CX_BOTTLE_CREATOR_APPID=com.codeweavers.c4.206`. The latter three values describe the GUI recipe state.

Evidence for the keys is `B/cxbottle.conf:11–121,124–270`, `R/bin/wine:387–477,535–723`, `R/lib/perl/CXBottle.pm:9–39` and the [launch pipeline](launch-pipeline.md).

The Perl lock uses an exclusive `flock` on `($TMPDIR or /tmp)/.wine-<euid>/bottle-<device>-<inode>.lock` (device and inode in hex). It validates the lock directory, keeps the lock file after release, and uses the `CX_BOTTLE_LOCKED` environment markers so nested launchers do not lock recursively. The launch lock covers setup/update rather than the Windows process lifespan. Bottle operations that need shutdown take the lock before requesting Wine session shutdown. The implementation logs a warning and continues if its lock acquisition fails. Wine separately keys its server directory by prefix device/inode. See `R/lib/perl/CXBottle.pm:290–339`, `CXUtils.pm:573–595,850–925`, `R/bin/wine:741–802`, `R/bin/cxbottle:546–592` and `S/wine/dlls/ntdll/unix/server.c:1324–1358`.

## Upgrade

On an ordinary private launch the script compares bottle and product build timestamps. A mismatch calls the template setup under the lock. The setup dispatches to upgrade for an existing bottle, and the template merges old config with the new baseline, refreshes timestamp/version, reruns the default INF without selecting a new Windows version, conditionally removes a legacy Templates symlink pointing directly to home, and applies scoped registry/menu/association migrations. Managed stubs can instead refresh from a master prefix through their recorded updater. See `R/bin/wine:550–650,741–802`, `T/setup:67–84,118–143` and `T/CXBT_win10_64.pm:269–359,469–675`.

For old bottles that copied bundled DXVK into Windows system directories, upgrade matches known hashes or the old `dxvkfiles.conf`, restores matching files from baseline Wine, removes corresponding overrides and deletes the DXVK tracking file. The settings migration maps former `WINEDXVK=1` or `WINED3DMETAL=1` into `CX_GRAPHICS_BACKEND` only if no backend is already configured, with DXVK tested first. It converts `WINEESYNC=1` to `WINEMSYNC=1` and removes the old esync key. See `T/CXBT_win10_64.pm:381–420,448–466,548–596`.
