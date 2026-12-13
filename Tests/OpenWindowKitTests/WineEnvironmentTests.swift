import Darwin
import Foundation
import XCTest
@testable import OpenWindowKit

final class WineEnvironmentTests: XCTestCase {
    private struct MockGraphicsBackendStrategy: GraphicsBackendStrategy {
        let forcedBackend: GraphicsBackend
        let delta: GraphicsBackendEnvironmentDelta

        func resolveBackend(
            requested: GraphicsBackend,
            runtime: WineRuntime,
            d3dmetal: D3DMetalComponent?
        ) -> GraphicsBackend {
            forcedBackend
        }

        func environmentDelta(
            for backend: GraphicsBackend,
            runtime: WineRuntime,
            d3dmetal: D3DMetalComponent?
        ) -> GraphicsBackendEnvironmentDelta {
            delta
        }
    }

    func testMinimalBaseRequiredVarsAndZeroParentEnvOrDYLDLeakage() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeSyntheticRuntime(at: home.appendingPathComponent("runtime"))
        let bottleDir = try paths.bottleDirectory(named: "steam")

        setenv("OPENWINDOW_TEST_PARENT_SENTINEL", "must_never_leak", 1)
        setenv("DYLD_TEST_PARENT_SENTINEL", "/tmp/evil", 1)
        defer {
            unsetenv("OPENWINDOW_TEST_PARENT_SENTINEL")
            unsetenv("DYLD_TEST_PARENT_SENTINEL")
        }

        let bottle = BottleConfig(
            name: "steam",
            graphicsBackend: .wined3d,
            msync: true,
            avx: true,
            metalHUD: false,
            env: [
                "DYLD_INSERT_LIBRARIES": "/tmp/bottle.dylib",
                "DYLD_LIBRARY_PATH": "/tmp/bottle_lib"
            ]
        )

        let env = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: CompatEntry(
                id: "c1",
                match: CompatMatch(exeName: "game.exe"),
                env: ["DYLD_FRAMEWORK_PATH": "/tmp/compat"]
            ),
            perGameOverride: PerGameOverride(
                env: ["DYLD_FALLBACK_LIBRARY_PATH": "/tmp/pergame"]
            ),
            overrides: WineEnvironmentOverrides(
                env: ["DYLD_IMAGE_SUFFIX": "_debug"]
            ),
            user: "tester",
            lang: "en_US.UTF-8",
            tmpDir: "/tmp/ow-tmp"
        )

        // Never leaks parent environment or any DYLD_* variable from any layer.
        XCTAssertNil(env["OPENWINDOW_TEST_PARENT_SENTINEL"])
        XCTAssertTrue(env.keys.filter { $0.hasPrefix("DYLD_") }.isEmpty)

        // Exact §5 minimal base + runtime/cache/teardown variables.
        let expectedKeys: Set<String> = [
            "HOME", "USER", "LANG", "TMPDIR", "PATH",
            "WINEPREFIX", "WINELOADER", "WINESERVER",
            "DOTNET_EnableWriteXorExecute", "XDG_CACHE_HOME",
            "DXMT_SHADER_CACHE_PATH", "DXVK_STATE_CACHE_PATH", "DXVK_LOG_PATH",
            "WINEDEBUG", "WINEMSYNC", "ROSETTA_ADVERTISE_AVX",
            "WINEDLLPATH", "WINEDLLOVERRIDES",
            "OW_GRAPHICS_BACKEND", "OW_COMPATDB", "OW_WINDOWS_USER"
        ]
        XCTAssertEqual(Set(env.keys), expectedKeys)

        XCTAssertEqual(env["HOME"], paths.homeDirectory.path)
        XCTAssertEqual(env["USER"], "tester")
        XCTAssertEqual(env["LANG"], "en_US.UTF-8")
        XCTAssertEqual(env["TMPDIR"], "/tmp/ow-tmp")
        XCTAssertEqual(env["PATH"], "\(runtime.binURL.path):/usr/bin:/bin")
        XCTAssertEqual(env["WINEPREFIX"], bottleDir.path)
        XCTAssertEqual(env["WINELOADER"], runtime.wineBinaryURL.path)
        XCTAssertEqual(env["WINESERVER"], runtime.wineserverBinaryURL.path)
        XCTAssertEqual(env["DOTNET_EnableWriteXorExecute"], "0")
        XCTAssertEqual(env["XDG_CACHE_HOME"], paths.cachesRoot.path)
        XCTAssertEqual(env["DXMT_SHADER_CACHE_PATH"], try paths.bottleDXMTShaderCacheDirectory(named: "steam").path)
        XCTAssertEqual(env["DXVK_STATE_CACHE_PATH"], try paths.bottleDXVKStateCacheDirectory(named: "steam").path)
        XCTAssertEqual(env["DXVK_LOG_PATH"], try paths.bottleDXVKLogsDirectory(named: "steam").path)
        XCTAssertEqual(env["OW_WINDOWS_USER"], "user")
        XCTAssertEqual(env["WINEDEBUG"], "-all")
        XCTAssertEqual(env["WINEMSYNC"], "1")
        XCTAssertEqual(env["ROSETTA_ADVERTISE_AVX"], "1")
        XCTAssertEqual(env["OW_GRAPHICS_BACKEND"], "wined3d")
        XCTAssertEqual(env["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertNil(env["OW_D3DMETAL_ROOT"])
        XCTAssertNil(env["CX_APPLEGPTK_LIBD3DSHARED_PATH"])
        XCTAssertEqual(env["WINEDLLPATH"], runtime.wineLibURL.path)
        XCTAssertFalse((env["WINEDLLPATH"] ?? "").contains("lib/graphics"))
        XCTAssertEqual(env["WINEDLLOVERRIDES"], "winemenubuilder.exe=d")

        // When avx == false, ROSETTA_ADVERTISE_AVX is omitted completely (never "0").
        let noAvxEnv = WineEnvironment.build(
            bottle: BottleConfig(name: "steam", avx: false),
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths
        )
        XCTAssertNil(noAvxEnv["ROSETTA_ADVERTISE_AVX"])

        // When includeCompatDB == false, OW_COMPATDB is omitted unless explicitly passed in overrides.env.
        let noCompatEnv = WineEnvironment.build(
            bottle: BottleConfig(name: "steam"),
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            overrides: WineEnvironmentOverrides(includeCompatDB: false)
        )
        XCTAssertNil(noCompatEnv["OW_COMPATDB"])

        let explicitCompatEnv = WineEnvironment.build(
            bottle: BottleConfig(name: "steam"),
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            overrides: WineEnvironmentOverrides(
                includeCompatDB: false,
                env: ["OW_COMPATDB": "/custom/compat.json"]
            )
        )
        XCTAssertEqual(explicitCompatEnv["OW_COMPATDB"], "/custom/compat.json")
    }

    func testFiveLayerOverridePrecedenceAndWinemenubuilderEnforcement() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeSyntheticRuntime(
            at: home.appendingPathComponent("runtime"),
            includeDXMT: true,
            includeDXVK: true
        )
        let bottleDir = try paths.bottleDirectory(named: "steam")
        let expectedCoreDLLPath = runtime.wineLibURL.path

        let bottle = BottleConfig(
            name: "steam",
            graphicsBackend: .wined3d,
            msync: true,
            avx: true,
            metalHUD: false,
            dllOverrides: [
                "winemenubuilder.exe": "n",
                "d3d11": "b",
                "xinput1_3": "b"
            ],
            env: [
                "LAYER_BOTTLE": "bottle",
                "LAYER_COMPAT": "bottle",
                "LAYER_PERGAME": "bottle",
                "LAYER_OVERRIDE": "bottle"
            ]
        )

        let compat = CompatEntry(
            id: "game",
            match: CompatMatch(steamAppID: 570),
            graphicsBackend: .dxvk,
            msync: false,
            avx: false,
            metalHUD: true,
            env: [
                "LAYER_COMPAT": "compat",
                "LAYER_PERGAME": "compat",
                "LAYER_OVERRIDE": "compat"
            ],
            dllOverrides: [
                "winemenubuilder.exe": "b",
                "xinput1_3": "n",
                "msvcp140": "n"
            ]
        )

        let perGame = PerGameOverride(
            graphicsBackend: .dxmt,
            msync: true,
            avx: false,
            metalHUD: false,
            dllOverrides: [
                "winemenubuilder.exe": "n,b",
                "msvcp140": "n,b",
                "vcruntime140": "n"
            ],
            env: [
                "LAYER_PERGAME": "perGame",
                "LAYER_OVERRIDE": "perGame"
            ]
        )

        let overrides = WineEnvironmentOverrides(
            graphicsBackend: .dxvk,
            msync: false,
            avx: true,
            metalHUD: true,
            enableDebugLogging: true,
            debugChannels: "+fps,+d3d",
            dllOverrides: [
                "winemenubuilder.exe": "n",
                "vcruntime140": "b"
            ],
            env: [
                "LAYER_OVERRIDE": "override",
                "LANG": "de_DE.UTF-8" // overrides minimal base
            ]
        )

        // 1. Bottle only
        let envBottle = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths
        )
        XCTAssertEqual(envBottle["WINEMSYNC"], "1")
        XCTAssertEqual(envBottle["ROSETTA_ADVERTISE_AVX"], "1")
        XCTAssertNil(envBottle["MTL_HUD_ENABLED"])
        XCTAssertEqual(envBottle["LAYER_COMPAT"], "bottle")
        XCTAssertEqual(envBottle["OW_GRAPHICS_BACKEND"], "wined3d")
        XCTAssertEqual(envBottle["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertEqual(envBottle["WINEDLLPATH"], expectedCoreDLLPath)
        XCTAssertTrue(envBottle["WINEDLLOVERRIDES"]?.contains("d3d11=b") == true)
        XCTAssertTrue(envBottle["WINEDLLOVERRIDES"]?.contains("winemenubuilder.exe=d") == true)

        // 2. Bottle < CompatDB
        let envCompat = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: compat
        )
        XCTAssertEqual(envCompat["WINEMSYNC"], "1", "msync is bottle-wide: the compat entry's false is ignored")
        XCTAssertNil(envCompat["ROSETTA_ADVERTISE_AVX"])
        XCTAssertEqual(envCompat["MTL_HUD_ENABLED"], "1")
        XCTAssertEqual(envCompat["LAYER_BOTTLE"], "bottle")
        XCTAssertEqual(envCompat["LAYER_COMPAT"], "compat")
        XCTAssertEqual(envCompat["OW_GRAPHICS_BACKEND"], "dxvk")
        XCTAssertEqual(envCompat["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertEqual(envCompat["WINEDLLPATH"], expectedCoreDLLPath)
        XCTAssertFalse((envCompat["WINEDLLPATH"] ?? "").contains("lib/graphics"))
        XCTAssertTrue(envCompat["WINEDLLOVERRIDES"]?.contains("xinput1_3=n") == true)
        XCTAssertTrue(envCompat["WINEDLLOVERRIDES"]?.contains("winemenubuilder.exe=d") == true)

        // 3. CompatDB < PerGame
        let envPerGame = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: compat,
            perGameOverride: perGame
        )
        XCTAssertEqual(envPerGame["WINEMSYNC"], "1")

        // MSync stays the bottle's even when a compat entry and a per-game value both disagree.
        var perGameNoMsync = perGame
        perGameNoMsync.msync = false
        let envNoMsync = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: compat,
            perGameOverride: perGameNoMsync
        )
        XCTAssertEqual(envNoMsync["WINEMSYNC"], "1")
        XCTAssertNil(envPerGame["ROSETTA_ADVERTISE_AVX"])
        XCTAssertNil(envPerGame["MTL_HUD_ENABLED"])
        XCTAssertEqual(envPerGame["LAYER_PERGAME"], "perGame")
        XCTAssertEqual(envPerGame["OW_GRAPHICS_BACKEND"], "dxmt")
        XCTAssertEqual(envPerGame["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertEqual(envPerGame["WINEDLLPATH"], expectedCoreDLLPath)
        XCTAssertFalse((envPerGame["WINEDLLPATH"] ?? "").contains("lib/graphics"))
        XCTAssertTrue(envPerGame["WINEDLLOVERRIDES"]?.contains("msvcp140=n,b") == true)
        XCTAssertTrue(envPerGame["WINEDLLOVERRIDES"]?.contains("winemenubuilder.exe=d") == true)

        // 4. PerGame < Explicit overrides
        let envOverride = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: compat,
            perGameOverride: perGame,
            overrides: overrides
        )
        XCTAssertEqual(envOverride["WINEMSYNC"], "0")
        XCTAssertEqual(envOverride["ROSETTA_ADVERTISE_AVX"], "1")
        XCTAssertEqual(envOverride["MTL_HUD_ENABLED"], "1")
        XCTAssertEqual(envOverride["WINEDEBUG"], "+fps,+d3d")
        XCTAssertEqual(envOverride["LANG"], "de_DE.UTF-8")
        XCTAssertEqual(envOverride["LAYER_BOTTLE"], "bottle")
        XCTAssertEqual(envOverride["LAYER_COMPAT"], "compat")
        XCTAssertEqual(envOverride["LAYER_PERGAME"], "perGame")
        XCTAssertEqual(envOverride["LAYER_OVERRIDE"], "override")
        XCTAssertEqual(envOverride["OW_GRAPHICS_BACKEND"], "dxvk")
        XCTAssertEqual(envOverride["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertEqual(envOverride["WINEDLLPATH"], expectedCoreDLLPath)
        XCTAssertFalse((envOverride["WINEDLLPATH"] ?? "").contains("lib/graphics"))

        let dllPairs = Set((envOverride["WINEDLLOVERRIDES"] ?? "").split(separator: ";").map(String.init))
        XCTAssertTrue(dllPairs.contains("winemenubuilder.exe=d"))
        XCTAssertTrue(dllPairs.contains("vcruntime140=b"))
        XCTAssertTrue(dllPairs.contains("msvcp140=n,b"))
        XCTAssertTrue(dllPairs.contains("xinput1_3=n"))
        // Bottle's explicit d3d11=b is preserved while strategy injects zero D3D overrides.
        XCTAssertTrue(dllPairs.contains("d3d11=b"))
        XCTAssertFalse(dllPairs.contains("d3d9=n,b"))
        XCTAssertFalse(dllPairs.contains("d3d10core=n,b"))

        // Debug logging enabled without explicit channels defaults to +err,+warn.
        let defaultDebugEnv = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            overrides: WineEnvironmentOverrides(enableDebugLogging: true)
        )
        XCTAssertEqual(defaultDebugEnv["WINEDEBUG"], "+err,+warn")

        // Non-empty debugChannels activates WINEDEBUG even if enableDebugLogging == false.
        let channelsOnlyEnv = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            overrides: WineEnvironmentOverrides(debugChannels: " +owcompat,+loaddll ")
        )
        XCTAssertEqual(channelsOnlyEnv["WINEDEBUG"], "+owcompat,+loaddll")

        // Whitespace-only debugChannels with enableDebugLogging == false falls back to -all.
        let blankChannelsEnv = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            overrides: WineEnvironmentOverrides(enableDebugLogging: false, debugChannels: "   ")
        )
        XCTAssertEqual(blankChannelsEnv["WINEDEBUG"], "-all")
    }

    func testDefaultGraphicsBackendStrategyAcrossAllBackendsAndAutoResolution() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let bottleDir = try paths.bottleDirectory(named: "steam")

        let d3dRoot = home.appendingPathComponent("d3dmetal-src", isDirectory: true)
        try TestFixtures.makeD3DMetalTree(at: d3dRoot)
        let d3dmetal = try D3DMetalManager(paths: paths).importComponent(from: d3dRoot, version: "3.0")

        let runtimeAll = try TestFixtures.makeSyntheticRuntime(
            at: home.appendingPathComponent("rt-all"),
            includeDXMT: true,
            includeDXVK: true,
            includeDXMTUnix: true,
            includeDXVKUnix: false
        )
        let runtimeDXVKOnly = try TestFixtures.makeSyntheticRuntime(
            at: home.appendingPathComponent("rt-dxvk"),
            includeDXMT: false,
            includeDXVK: true
        )
        let runtimeNone = try TestFixtures.makeSyntheticRuntime(
            at: home.appendingPathComponent("rt-none"),
            includeDXMT: false,
            includeDXVK: false
        )

        let expectedCoreDLLPaths = [runtimeAll.wineLibURL.path]
        let expectedCoreDLLPathString = expectedCoreDLLPaths.joined(separator: ":")

        let strategy = DefaultGraphicsBackendStrategy()

        // Teardown contract: .auto is preserved as .auto for runtime per-executable selection.
        XCTAssertEqual(strategy.resolveBackend(requested: .auto, runtime: runtimeAll, d3dmetal: d3dmetal), .auto)
        XCTAssertEqual(strategy.resolveBackend(requested: .auto, runtime: runtimeDXVKOnly, d3dmetal: d3dmetal), .auto)
        XCTAssertEqual(strategy.resolveBackend(requested: .auto, runtime: runtimeDXVKOnly, d3dmetal: nil), .auto)
        XCTAssertEqual(strategy.resolveBackend(requested: .auto, runtime: runtimeNone, d3dmetal: nil), .auto)

        // Explicit .d3dmetal falls back to .auto when d3dmetal == nil, and stays .d3dmetal when present.
        XCTAssertEqual(strategy.resolveBackend(requested: .d3dmetal, runtime: runtimeDXVKOnly, d3dmetal: nil), .auto)
        XCTAssertEqual(strategy.resolveBackend(requested: .d3dmetal, runtime: runtimeNone, d3dmetal: nil), .auto)
        XCTAssertEqual(strategy.resolveBackend(requested: .d3dmetal, runtime: runtimeNone, d3dmetal: d3dmetal), .d3dmetal)

        // Explicit non-d3dmetal backends are preserved verbatim.
        XCTAssertEqual(strategy.resolveBackend(requested: .dxmt, runtime: runtimeNone, d3dmetal: nil), .dxmt)
        XCTAssertEqual(strategy.resolveBackend(requested: .dxvk, runtime: runtimeNone, d3dmetal: nil), .dxvk)
        XCTAssertEqual(strategy.resolveBackend(requested: .wined3d, runtime: runtimeAll, d3dmetal: d3dmetal), .wined3d)

        // Strategy delta never prepends WINEDLLPATH or injects D3D WINEDLLOVERRIDES.
        let autoDeltaNoD3D = strategy.environmentDelta(for: .auto, runtime: runtimeAll, d3dmetal: nil, paths: paths)
        XCTAssertTrue(autoDeltaNoD3D.prependWineDLLPaths.isEmpty)
        XCTAssertTrue(autoDeltaNoD3D.dllOverrides.isEmpty)
        XCTAssertEqual(
            autoDeltaNoD3D.extraEnv,
            [
                "OW_GRAPHICS_BACKEND": "auto"
            ]
        )

        let autoDeltaWithD3D = strategy.environmentDelta(for: .auto, runtime: runtimeAll, d3dmetal: d3dmetal, paths: paths)
        XCTAssertTrue(autoDeltaWithD3D.prependWineDLLPaths.isEmpty)
        XCTAssertTrue(autoDeltaWithD3D.dllOverrides.isEmpty)
        XCTAssertEqual(
            autoDeltaWithD3D.extraEnv,
            [
                "OW_GRAPHICS_BACKEND": "auto",
                "OW_D3DMETAL_ROOT": d3dmetal.rootURL.path
            ]
        )

        // .auto environment (without and with D3DMetal)
        let autoEnvNoD3D = WineEnvironment.build(
            bottle: BottleConfig(name: "steam", graphicsBackend: .auto),
            bottleDirectory: bottleDir,
            runtime: runtimeAll,
            paths: paths
        )
        XCTAssertEqual(autoEnvNoD3D["OW_GRAPHICS_BACKEND"], "auto")
        XCTAssertEqual(autoEnvNoD3D["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertNil(autoEnvNoD3D["OW_D3DMETAL_ROOT"])
        XCTAssertNil(autoEnvNoD3D["CX_APPLEGPTK_LIBD3DSHARED_PATH"])
        XCTAssertEqual(autoEnvNoD3D["WINEDLLPATH"], expectedCoreDLLPathString)
        XCTAssertEqual(autoEnvNoD3D["WINEDLLOVERRIDES"], "winemenubuilder.exe=d")

        let autoEnvWithD3D = WineEnvironment.build(
            bottle: BottleConfig(name: "steam", graphicsBackend: .auto),
            bottleDirectory: bottleDir,
            runtime: runtimeAll,
            paths: paths,
            d3dmetal: d3dmetal
        )
        XCTAssertEqual(autoEnvWithD3D["OW_GRAPHICS_BACKEND"], "auto")
        XCTAssertEqual(autoEnvWithD3D["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertEqual(autoEnvWithD3D["OW_D3DMETAL_ROOT"], d3dmetal.rootURL.path)
        XCTAssertFalse((autoEnvWithD3D["OW_D3DMETAL_ROOT"] ?? "").hasSuffix("/wine"))
        XCTAssertNil(autoEnvWithD3D["CX_APPLEGPTK_LIBD3DSHARED_PATH"])
        XCTAssertEqual(autoEnvWithD3D["WINEDLLPATH"], expectedCoreDLLPathString)
        XCTAssertEqual(autoEnvWithD3D["WINEDLLOVERRIDES"], "winemenubuilder.exe=d")

        // .dxmt and .dxvk environments never include lib/graphics/... or D3D overrides.
        for backend in [GraphicsBackend.dxmt, .dxvk, .wined3d] {
            let env = WineEnvironment.build(
                bottle: BottleConfig(name: "steam", graphicsBackend: backend),
                bottleDirectory: bottleDir,
                runtime: runtimeAll,
                paths: paths
            )
            let dllPaths = (env["WINEDLLPATH"] ?? "").split(separator: ":").map(String.init)
            XCTAssertEqual(dllPaths, expectedCoreDLLPaths)
            XCTAssertFalse(dllPaths.contains { $0.contains("lib/graphics") })
            XCTAssertEqual(env["OW_GRAPHICS_BACKEND"], backend.rawValue)
            XCTAssertEqual(env["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
            XCTAssertNil(env["OW_D3DMETAL_ROOT"])
            XCTAssertNil(env["CX_APPLEGPTK_LIBD3DSHARED_PATH"])
            XCTAssertEqual(env["WINEDLLOVERRIDES"], "winemenubuilder.exe=d")
        }

        // .d3dmetal environment with d3dmetal == nil falls back to auto without OW_D3DMETAL_ROOT.
        let d3dFallbackEnv = WineEnvironment.build(
            bottle: BottleConfig(name: "steam", graphicsBackend: .d3dmetal),
            bottleDirectory: bottleDir,
            runtime: runtimeAll,
            paths: paths,
            d3dmetal: nil
        )
        XCTAssertEqual(d3dFallbackEnv["OW_GRAPHICS_BACKEND"], "auto")
        XCTAssertEqual(d3dFallbackEnv["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertNil(d3dFallbackEnv["OW_D3DMETAL_ROOT"])
        XCTAssertNil(d3dFallbackEnv["CX_APPLEGPTK_LIBD3DSHARED_PATH"])
        XCTAssertEqual(d3dFallbackEnv["WINEDLLPATH"], expectedCoreDLLPathString)
        XCTAssertEqual(d3dFallbackEnv["WINEDLLOVERRIDES"], "winemenubuilder.exe=d")

        // .d3dmetal environment with d3dmetal != nil emits OW_D3DMETAL_ROOT=<version root> and never CX_APPLEGPTK_LIBD3DSHARED_PATH.
        let d3dEnv = WineEnvironment.build(
            bottle: BottleConfig(name: "steam", graphicsBackend: .d3dmetal),
            bottleDirectory: bottleDir,
            runtime: runtimeAll,
            paths: paths,
            d3dmetal: d3dmetal
        )
        XCTAssertEqual(d3dEnv["OW_GRAPHICS_BACKEND"], "d3dmetal")
        XCTAssertEqual(d3dEnv["OW_COMPATDB"], try paths.mergedCompatDBFile(bottle: "steam").path)
        XCTAssertEqual(d3dEnv["OW_D3DMETAL_ROOT"], d3dmetal.rootURL.path)
        XCTAssertNil(d3dEnv["CX_APPLEGPTK_LIBD3DSHARED_PATH"])
        XCTAssertEqual(d3dEnv["WINEDLLPATH"], expectedCoreDLLPathString)
        XCTAssertFalse((d3dEnv["WINEDLLPATH"] ?? "").contains(d3dmetal.rootURL.path))
        XCTAssertEqual(d3dEnv["WINEDLLOVERRIDES"], "winemenubuilder.exe=d")
    }

    func testCustomMockGraphicsBackendStrategyInjection() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeSyntheticRuntime(at: home.appendingPathComponent("rt"))
        let bottleDir = try paths.bottleDirectory(named: "steam")

        let customPrepend = "/custom/graphics/backend"
        let mockStrategy = MockGraphicsBackendStrategy(
            forcedBackend: .dxmt,
            delta: GraphicsBackendEnvironmentDelta(
                prependWineDLLPaths: [customPrepend],
                dllOverrides: ["dxgi": "n", "winemenubuilder.exe": "n"],
                extraEnv: ["CUSTOM_BACKEND_ENV": "active", "DYLD_MOCK": "strip-me"]
            )
        )

        let env = WineEnvironment.build(
            bottle: BottleConfig(name: "steam", graphicsBackend: .auto, dllOverrides: [:]),
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            strategy: mockStrategy
        )

        XCTAssertTrue((env["WINEDLLPATH"] ?? "").hasPrefix("\(customPrepend):"))
        XCTAssertEqual(env["CUSTOM_BACKEND_ENV"], "active")
        XCTAssertNil(env["DYLD_MOCK"])
        let dllPairs = Set((env["WINEDLLOVERRIDES"] ?? "").split(separator: ";").map(String.init))
        XCTAssertTrue(dllPairs.contains("dxgi=n"))
        XCTAssertTrue(dllPairs.contains("winemenubuilder.exe=d"))
    }
}
