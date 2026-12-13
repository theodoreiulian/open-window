import Foundation

/// Environment additions produced by selecting a graphics translation backend.
public struct GraphicsBackendEnvironmentDelta: Sendable, Equatable {
    public var prependWineDLLPaths: [String]
    public var dllOverrides: [String: String]
    public var extraEnv: [String: String]

    public init(
        prependWineDLLPaths: [String] = [],
        dllOverrides: [String: String] = [:],
        extraEnv: [String: String] = [:]
    ) {
        self.prependWineDLLPaths = prependWineDLLPaths
        self.dllOverrides = dllOverrides
        self.extraEnv = extraEnv
    }
}

/// Strategy deciding how `.auto` resolves and what `WINEDLLPATH`/`WINEDLLOVERRIDES`/env a backend needs.
public protocol GraphicsBackendStrategy: Sendable {
    func resolveBackend(
        requested: GraphicsBackend,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?
    ) -> GraphicsBackend

    func environmentDelta(
        for backend: GraphicsBackend,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?
    ) -> GraphicsBackendEnvironmentDelta

    func environmentDelta(
        for backend: GraphicsBackend,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?,
        paths: OpenWindowPaths
    ) -> GraphicsBackendEnvironmentDelta
}

public extension GraphicsBackendStrategy {
    func environmentDelta(
        for backend: GraphicsBackend,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?,
        paths: OpenWindowPaths
    ) -> GraphicsBackendEnvironmentDelta {
        environmentDelta(for: backend, runtime: runtime, d3dmetal: d3dmetal)
    }
}

/// Default graphics backend strategy delegating per-executable backend selection to the runtime via `OW_*` env vars.
public struct DefaultGraphicsBackendStrategy: GraphicsBackendStrategy {
    public init() {}

    public func resolveBackend(
        requested: GraphicsBackend,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?
    ) -> GraphicsBackend {
        switch requested {
        case .auto:
            return .auto
        case .d3dmetal:
            return d3dmetal != nil ? .d3dmetal : .auto
        case .dxmt, .dxvk, .wined3d:
            return requested
        }
    }

    public func environmentDelta(
        for backend: GraphicsBackend,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?
    ) -> GraphicsBackendEnvironmentDelta {
        environmentDelta(for: backend, runtime: runtime, d3dmetal: d3dmetal, paths: .live)
    }

    public func environmentDelta(
        for backend: GraphicsBackend,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?,
        paths: OpenWindowPaths
    ) -> GraphicsBackendEnvironmentDelta {
        let resolved = resolveBackend(requested: backend, runtime: runtime, d3dmetal: d3dmetal)
        var extraEnv: [String: String] = [
            "OW_GRAPHICS_BACKEND": resolved.rawValue
        ]
        if let d3dmetal {
            extraEnv["OW_D3DMETAL_ROOT"] = d3dmetal.rootURL.path
        }

        return GraphicsBackendEnvironmentDelta(
            prependWineDLLPaths: [],
            dllOverrides: [:],
            extraEnv: extraEnv
        )
    }
}

/// Per-launch explicit overrides applied at highest precedence over bottle, compatDB, and per-game config.
public struct WineEnvironmentOverrides: Sendable, Equatable {
    public var graphicsBackend: GraphicsBackend?
    public var msync: Bool?
    public var avx: Bool?
    public var metalHUD: Bool?
    public var retina: Bool?
    public var includeCompatDB: Bool
    public var enableDebugLogging: Bool
    public var debugChannels: String?
    public var dllOverrides: [String: String]
    public var env: [String: String]

    public init(
        graphicsBackend: GraphicsBackend? = nil,
        msync: Bool? = nil,
        avx: Bool? = nil,
        metalHUD: Bool? = nil,
        retina: Bool? = nil,
        includeCompatDB: Bool = true,
        enableDebugLogging: Bool = false,
        debugChannels: String? = nil,
        dllOverrides: [String: String] = [:],
        env: [String: String] = [:]
    ) {
        self.graphicsBackend = graphicsBackend
        self.msync = msync
        self.avx = avx
        self.metalHUD = metalHUD
        self.retina = retina
        self.includeCompatDB = includeCompatDB
        self.enableDebugLogging = enableDebugLogging
        self.debugChannels = debugChannels
        self.dllOverrides = dllOverrides
        self.env = env
    }
}

/// Composes an explicit, deterministic Wine launch environment without inheriting host `ProcessInfo` or `DYLD_*`.
public struct WineEnvironment: Sendable {
    /// Variables naming directories that must exist before Wine starts. `WineProcessManager` creates
    /// each absolute value inside the §3 footprint before every launch.
    public static let launchDirectoryVariables = ["DXMT_SHADER_CACHE_PATH", "DXVK_STATE_CACHE_PATH", "DXVK_LOG_PATH"]

    public static func build(
        bottle: BottleConfig,
        bottleDirectory: URL,
        runtime: WineRuntime,
        paths: OpenWindowPaths = .live,
        compatEntry: CompatEntry? = nil,
        perGameOverride: PerGameOverride? = nil,
        overrides: WineEnvironmentOverrides = .init(),
        d3dmetal: D3DMetalComponent? = nil,
        strategy: any GraphicsBackendStrategy = DefaultGraphicsBackendStrategy(),
        user: String? = nil,
        lang: String = "en_US.UTF-8",
        tmpDir: String = NSTemporaryDirectory()
    ) -> [String: String] {
        var env: [String: String] = [:]

        // 1. Minimal base environment (never inherits ProcessInfo.processInfo.environment).
        env["HOME"] = paths.homeDirectory.path
        // Wine derives WINEUSERNAME from USER; never pass the macOS login unless the bottle predates windowsUser.
        env["USER"] = user ?? bottle.effectiveWindowsUser()
        // The runtime's GetUserName() and C:\users\<name> (wine-user-name.patch). Unset for legacy
        // bottles without windowsUser, which keeps their C:\users\crossover profile.
        if let windowsUser = bottle.runtimeWindowsUser {
            env["OW_WINDOWS_USER"] = windowsUser
        }
        env["LANG"] = lang
        env["TMPDIR"] = tmpDir
        env["PATH"] = "\(runtime.binURL.path):/usr/bin:/bin"

        // 2. Runtime vars and §3 cache containment.
        env["WINEPREFIX"] = bottleDirectory.path
        env["WINELOADER"] = runtime.wineBinaryURL.path
        env["WINESERVER"] = runtime.wineserverBinaryURL.path
        env["DOTNET_EnableWriteXorExecute"] = "0"
        env["XDG_CACHE_HOME"] = paths.cachesRoot.path
        // Absolute per-bottle caches and logs; otherwise DXMT writes under DARWIN_USER_CACHE_DIR and
        // DXVK next to the game or into the working directory (runtime/BACKENDS.md).
        if let dxmtCache = try? paths.bottleDXMTShaderCacheDirectory(named: bottle.name),
           let dxvkCache = try? paths.bottleDXVKStateCacheDirectory(named: bottle.name),
           let dxvkLogs = try? paths.bottleDXVKLogsDirectory(named: bottle.name)
        {
            env["DXMT_SHADER_CACHE_PATH"] = dxmtCache.path
            env["DXVK_STATE_CACHE_PATH"] = dxvkCache.path
            env["DXVK_LOG_PATH"] = dxvkLogs.path
        }

        let trimmedDebugChannels = overrides.debugChannels?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDebugChannels = trimmedDebugChannels?.isEmpty == false
        if overrides.enableDebugLogging || hasDebugChannels {
            if let trimmedDebugChannels, !trimmedDebugChannels.isEmpty {
                env["WINEDEBUG"] = trimmedDebugChannels
            } else {
                env["WINEDEBUG"] = "+err,+warn"
            }
        } else {
            env["WINEDEBUG"] = "-all"
        }

        // 3-5. Resolve settings across bottle -> compatEntry -> perGameOverride -> overrides.
        let requestedBackend = overrides.graphicsBackend
            ?? perGameOverride?.graphicsBackend
            ?? compatEntry?.graphicsBackend
            ?? bottle.graphicsBackend
        let resolvedBackend = strategy.resolveBackend(
            requested: requestedBackend,
            runtime: runtime,
            d3dmetal: d3dmetal
        )
        // MSync is a mode of the bottle's wineserver, and every process must use the server's mode:
        // a client with WINEMSYNC=1 whose wineserver started without it exits at once
        // ("msync_init Failed bootstrap_look_up"). Whichever process starts first (a `reg add`, or
        // Steam) starts the server, so compat DB and per-game values cannot apply. Only the
        // bottle's value counts, or an explicit override from a caller that restarts the server.
        let effectiveMsync = overrides.msync ?? bottle.msync
        let effectiveAvx = overrides.avx
            ?? perGameOverride?.avx
            ?? compatEntry?.avx
            ?? bottle.avx
        let effectiveMetalHUD = overrides.metalHUD
            ?? perGameOverride?.metalHUD
            ?? compatEntry?.metalHUD
            ?? bottle.metalHUD
        // Retina mode is not an environment setting: winemac reads it from the bottle's registry,
        // which BottleManager.applyRetinaMode writes from bottle.retina (per-game values cannot apply).

        env["WINEMSYNC"] = effectiveMsync ? "1" : "0"
        if effectiveAvx {
            env["ROSETTA_ADVERTISE_AVX"] = "1"
        }
        if effectiveMetalHUD {
            env["MTL_HUD_ENABLED"] = "1"
        }

        let delta = strategy.environmentDelta(
            for: resolvedBackend,
            runtime: runtime,
            d3dmetal: d3dmetal,
            paths: paths
        )

        var dllSearchPaths = delta.prependWineDLLPaths + [runtime.wineLibURL.path]
        var seenPaths = Set<String>()
        dllSearchPaths = dllSearchPaths.filter { seenPaths.insert($0).inserted }
        env["WINEDLLPATH"] = dllSearchPaths.joined(separator: ":")

        // Merge extra environment variables in precedence order:
        // graphics delta -> bottle -> compatEntry -> perGameOverride -> explicit overrides.
        for (key, value) in delta.extraEnv {
            env[key] = value
        }
        // Each bottle has its own merged compat database (see OpenWindowPaths.mergedCompatDBFile).
        if let compatDB = try? paths.mergedCompatDBFile(bottle: bottle.name) {
            env["OW_COMPATDB"] = compatDB.path
        }
        for (key, value) in bottle.env {
            env[key] = value
        }
        if let compatEnv = compatEntry?.env {
            for (key, value) in compatEnv {
                env[key] = value
            }
        }
        if let perGameEnv = perGameOverride?.env {
            for (key, value) in perGameEnv {
                env[key] = value
            }
        }
        if !overrides.includeCompatDB {
            env.removeValue(forKey: "OW_COMPATDB")
        }
        for (key, value) in overrides.env {
            env[key] = value
        }

        // Merge DLL overrides in precedence order and always enforce winemenubuilder.exe=d.
        var dllOverrides: [String: String] = [:]
        for (dll, mode) in delta.dllOverrides {
            dllOverrides[dll] = mode
        }
        for (dll, mode) in bottle.dllOverrides {
            dllOverrides[dll] = mode
        }
        if let compatDLLs = compatEntry?.dllOverrides {
            for (dll, mode) in compatDLLs {
                dllOverrides[dll] = mode
            }
        }
        if let perGameDLLs = perGameOverride?.dllOverrides {
            for (dll, mode) in perGameDLLs {
                dllOverrides[dll] = mode
            }
        }
        for (dll, mode) in overrides.dllOverrides {
            dllOverrides[dll] = mode
        }
        dllOverrides["winemenubuilder.exe"] = "d"

        env["WINEDLLOVERRIDES"] = dllOverrides.keys.sorted()
            .compactMap { key in
                guard let mode = dllOverrides[key] else { return nil }
                return "\(key)=\(mode)"
            }
            .joined(separator: ";")

        // Never allow any DYLD_* variable to pass through.
        return env.filter { !$0.key.hasPrefix("DYLD_") }
    }
}
