# Steam recipe

The installed recipe collection is `U/tie/crossover.tie`. App ID `com.codeweavers.c4.206` appears in eight versioned definitions. The most recent declares CrossOver 25 as its minimum and uses `win10_64`. It identifies installation by Steam uninstall key/display-name patterns and groups the application in a Steam bottle. Earlier profiles include XP/7 and older registry operations that do not appear in the 25+ profile. See `crossover.tie:14245–16916`, particularly `16627–16628,16870–16915`.

| Item | Evidence from the 25+ definition |
| --- | --- |
| Installer and caching | Uses a CodeWeavers `/redirect/steamMSI` URL with language variants, recognizes both `SteamInstall.msi` and `SteamSetup.exe`, and requests a fresh download each time. The HTTPS version of the generic and English redirect returned HTTP 302 pointing at `http://media.steampowered.com/client/installer/SteamSetup.exe` in this inspection. The project can use the HTTPS link published on Valve's download page. See `crossover.tie:16872–16881,16910`. [Valve Steam download page](https://store.steampowered.com/about/) |
| Silent flags | The Steam definition contains no explicit installer argument or silent-option field. CodeWeavers' walkthrough shows that the normal Steam path runs an interactive installer and starts Steam at the end. The effective EXE or MSI flags supplied by the generic installer runner are unverified. [CodeWeavers Steam walkthrough](https://support.codeweavers.com/en_US/installing-steam-in-crossover) Capture the installer argv before treating any silent switch as CrossOver behavior. See `crossover.tie:16882–16915`. |
| Installer environment | `WINE_WAIT_CHILD_PIPE_IGNORE=steam.exe`. Wine closes the inherited wait descriptor in the designated child, so an auto-started Steam client does not keep an installer process-tree wait open. See `crossover.tie:16909–16914` and `S/wine/dlls/ntdll/unix/server.c:1752–1779`. |
| Runtime launch args and registry | The current Steam-specific definition has no post-install Steam registry fix, special launch arguments or Steam executable DLL override. Its history comments document removal of GPU-accelerated webview disabling, forced 32-bit CEF/LargeAddressAware, and older adjustments. The standard bottle INF independently adds alternate-loader suppression entries named `steam` and `steamsysinfo`. The open Wine path tests entry existence even though their values are zero, unless the allowlist branch takes precedence. See `crossover.tie:16882–16915`, `R/share/crossover/bottle_data/crossover.inf:426–432` and `S/wine/dlls/ntdll/unix/process.c:296–307,357–384`. |

## Dependencies

Steam uses the virtual **Game Launcher Dependencies** recipe (`com.codeweavers.c4.21822`). In order it requests these components. See `crossover.tie:16904,266535–266556`.

| Dependency | Effect and source |
| --- | --- |
| Core Fonts (`6959`) | Virtual set of eleven Microsoft core font components. `crossover.tie:104286–104488` |
| Visual C++ Redistributable, latest x64 (`16524`) | Also depends on the x86 redistributable (`16523`). `crossover.tie:238019–238098` |
| D3DCompiler 47 x64 (`21152`) | Includes the x86 counterpart (`21823`). The component installs the compiler DLLs without forcing native load order. This recipe concern is distinct from selecting a rendering backend. `crossover.tie:265278–265319,266557–266581` |
| Asian Fonts Component (`14628`) | Adobe Source Han Sans packages for Japanese, Korean, Simplified Chinese and Traditional Chinese. `crossover.tie:221774–221813` and referenced app IDs `14606`, `14609`, `14605`, `14608` |
| Enable MSync (`21821`) | Mac-only virtual recipe. The recipe documents installer-core handling and has no explicit environment assignment. The live recipe wrote `WINEMSYNC=1` to `U/Bottles/Steam/cxbottle.conf` and restarted the server with it before running SteamSetup. `crossover.tie:266515–266534`, [MSync](launch-pipeline.md#msync) |

During dependency installation on 2026-12-08 at 16:29 UTC, the coordinator captured the x86 VC++ redistributable argv while the bootstrap log had stopped after detection. Its command line was `winewrapper.exe --new-console --wait-children --no-convert --run -- Y:\Library\Caches\com.codeweavers.CrossOver\installers\<hash>.VC_redist.x86.exe`. The current `dosdevices/y:` points to the user's home, making the GUI's cached package available to the Windows process. This matches the interactive prerequisite window waiting for license acceptance. Its arguments describe that prerequisite. SteamSetup has its own argument vector.

The fixture at 16:27 UTC on 2026-12-08 contained x86-64 and i386 copies of `vcruntime140.dll` and `d3dcompiler_47.dll` in the expected system directories. See `U/Bottles/Steam/drive_c/windows/{system32,syswow64}` and `file` on those paths. `user.reg:219–226` included both Steam alternate-loader suppression entries.

At 16:30 UTC the Windows `SteamSetup.exe` process ran from the same `Y:\Library\Caches\com.codeweavers.CrossOver\installers` directory. The process snapshot showed no switches and then an initial `steam.exe` process. `file` identified that first executable as i386 at 16:30 UTC. By 16:31 UTC the current `steam.exe` and `bin/cef/cef.win64/steamwebhelper.exe` were both x86-64, with the old launcher preserved as `steam.exe.old`. Evidence comes from `ps eww`, `ps -axo pid,ppid,comm` and the PE files under `U/Bottles/Steam/drive_c/Program Files (x86)/Steam`.

## Diagnostics and open implementation

The installed `U/cxfixes.xml` identifies release `20260715` at line 1. Its text contains no match for Steam, Valve or the app ID. The Steam recipe requests Linux-oriented diagnostics for missing OpenGL, Xrandr and PulseAudio, OpenGL-related checks, and a `Closed` check. The fix catalog contains matching library and OpenGL families, including distribution/architecture-specific entries. These diagnostics point to system-level checks. Steam's registry behavior is covered by the recipe and bottle INF above. See `crossover.tie:16904–16909`, `cxfixes.xml:2914–3045,5613–5688,7237–7324,7887–7987`.

For Open Window, use Valve's HTTPS `https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe`, validate its vendor signature as required by `ARCHITECTURE.md` §6, and launch the installer in a Win10 64-bit WoW64 prefix. Use the actual installer process result and Steam installation state as completion evidence. Verify generic installer arguments and the need for each shipped dependency on a clean prefix before deciding which recipe actions to implement. See [open questions](OPEN_QUESTIONS.md).
