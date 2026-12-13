# Per-process compatibility database

The published Wine source opens `cxcompatdb.so` from the directory containing `ntdll.so` during each process's first-thread setup. It also exposes a function to prepend a builtin DLL root and a function to add a process-local load-order override. `nm -gU R/lib/wine/x86_64-unix/ntdll.so` lists those symbols at Mach-O addresses `0x1def0` and `0x24300` respectively. The archive has the caller and helper functions, with no compat library implementation. See `S/wine/dlls/ntdll/unix/loader.c:367–385,2221–2261` and `loadorder.c:255–339`.

The table uses ASCII string file offsets in `R/lib/wine/x86_64-unix/cxcompatdb.so`. Parser messages and labels establish supported concepts. Descriptions of runtime semantics are **inferred** where the source does not establish them.

| Observed interface | Inferred behavior |
| --- | --- |
| `path_suffix`, `steam_game_id`, optional `os`, description, ordered rules and `first_matching_hack` (`0xc9a4–0xc9ed,0xd40e–0xd898`) | Rules can target an executable path suffix or Steam game ID, can be filtered by OS, and likely return a first matching action of a given kind. Case folding, Steam ID origin and tie-breaking remain open. |
| `append_cmd_line`, `append`, `required_args`, `forbidden_args`, boolean `insert` (`0xc42f–0xc4d0,0xca2e–0xcbd2`) | Conditionally append or insert arguments when starting a Windows child. |
| `replace_exe_path`, `substring`, `replacement`, and `ImagePathName` diagnostics (`0xc4e8–0xc591,0xcbe9–0xcd3f`) | Substitute part of the child executable path. |
| `env_vars` and a string-valued `vars` object (`0xc5e2–0xc640,0xcd50–0xceed`) | Add or replace environment variables in the child's Windows environment. |
| `graphics_backend`, `backend`, `force`, `CX_GRAPHICS_BACKEND` and `CX_ACTIVE_GRAPHICS_BACKEND` (`0xc316,0xc860–0xc8be,0xcef6–0xcfe0,0xda45–0xdb97`) | Select a backend and prepend its Wine search root early in the process. See [graphics](graphics.md) for the open loader and win32u consumers. |
| `dll_overrides`, array `overrides`, and `add_load_order_override` (`0xc8c5,0xcfeb–0xd169,0xd9b9–0xda1a`) | Supply per-process DLL load-order entries. |
| `redirect_nvngx_to_d3dmetal`, backend names, a Unix NT path to D3DMetal's `nvngx.dll`, and `NtCreateFile` references (`0xc316–0xc40c,0xc769–0xc827`) | Backend-aware interception of an NGX open. Whether this action is a built-in rule or exposed through the rule grammar is unverified. |
| `NtCreateUserProcess`, `NtCreateFile`, `KeServiceDescriptorTable` and syscall patch messages (`0xc769–0xc827`) | Hooks around child launch and file opening are consistent with the operations above. |

The same binary names `CX_HOME`, a versioned `compatdb-%d.dat`, a signature sidecar and the public key in `R/share/crossover/data/tie.pub`. It has branches described by messages about an embedded default and an on-disk database, as well as schema/timestamp validation. These are string observations, including the default-vs-disk selection messages. See offsets `0xc66d–0xc756,0xc8d3–0xc98e,0xd1e5–0xd3e2`. No database contents were used.

## Open Window schema proposal

Use `schemaVersion: 1` and an array of rules. The example uses fictional process names and a placeholder Steam ID.

```json
{
  "schemaVersion": 1,
  "rules": [
    {
      "id": "sample-dx11",
      "match": {
        "exe": "samplegame.exe",
        "steamAppId": "123456",
        "peArchitecture": "x86_64"
      },
      "backend": "dxmt",
      "environment": { "DXMT_ENABLE_NVEXT": "1" },
      "dllOverrides": {},
      "arguments": { "append": [], "require": [], "forbid": [] }
    }
  ]
}
```

- Require a unique rule ID and at least one match field. Use a case-insensitive executable basename or normalized Windows path suffix, an exact decimal Steam ID string and an architecture enum. Combine predicates within a rule with AND. Host OS or OS range can be optional fields when a demonstrated fix needs them.
- Use enumerated backend names `auto`, `wined3d`, `dxvk`, `dxmt`, and `d3dmetal`. Treat overrides and environment as string maps with validated names and values. Represent argument edits as arrays of individual tokens. Evaluate guards on tokens and serialize once at launch. Prefer validated, component-scoped redirects for proven needs such as NGX, with targets resolved through the runtime manifest.
- Apply at most one rule per field using explicit array order within each policy file. Resolve defaults, matching DB fields and explicit per-game settings in the order specified by `ARCHITECTURE.md` §5. Validate JSON in the Swift layer and pass the backend policy to the early Wine hook so Steam-created children are also matched using their own image. Launcher-owned environment, library/prefix paths and component names stay under Open Window control. See [graphics](graphics.md).
