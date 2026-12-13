import Foundation
import XCTest
@testable import OpenWindowKit

final class PerGameSettingsTests: XCTestCase {
    func testKeysParseWithAliasesAndRejectUnknownOrUnsafeNames() throws {
        XCTAssertEqual(try PerGameSettingKey(parsing: "backend"), .graphicsBackend)
        XCTAssertEqual(try PerGameSettingKey(parsing: "metal_hud"), .metalHUD)
        XCTAssertEqual(try PerGameSettingKey(parsing: "env.DXMT_LOG_LEVEL"), .env("DXMT_LOG_LEVEL"))
        XCTAssertEqual(try PerGameSettingKey(parsing: "dll.d3d11"), .dll("d3d11"))
        XCTAssertEqual(try PerGameSettingKey(parsing: "appendArgs"), .appendArguments)
        XCTAssertEqual(try PerGameSettingKey(parsing: "args"), .arguments)
        XCTAssertThrowsError(try PerGameSettingKey(parsing: "fps"))
        XCTAssertThrowsError(try PerGameSettingKey(parsing: "env.1BAD"))
        XCTAssertThrowsError(try PerGameSettingKey(parsing: "dll.a=b"))

        XCTAssertTrue(PerGameSettingKey.graphicsBackend.reachesProcessesSteamStarts)
        XCTAssertTrue(PerGameSettingKey.env("X").reachesProcessesSteamStarts)
        XCTAssertFalse(PerGameSettingKey.msync.reachesProcessesSteamStarts)
        XCTAssertFalse(PerGameSettingKey.arguments.reachesProcessesSteamStarts)
    }

    func testGameKeysAreAppIDsOrExecutableNames() throws {
        XCTAssertEqual(try PerGameSettings.gameKey(for: "460920"), "460920")
        XCTAssertEqual(try PerGameSettings.gameKey(for: "steam:460920"), "460920")
        XCTAssertEqual(try PerGameSettings.gameKey(for: "C:\\Games\\Steep\\Steep.exe"), "Steep.exe")
        XCTAssertThrowsError(try PerGameSettings.gameKey(for: "steam:abc"))
    }

    func testApplyAndResetEveryKey() throws {
        var override = PerGameOverride()
        try PerGameSettings.apply(.graphicsBackend, value: "DXMT", to: &override)
        try PerGameSettings.apply(.metalHUD, value: "on", to: &override)
        try PerGameSettings.apply(.msync, value: "false", to: &override)
        try PerGameSettings.apply(.env("DXMT_LOG_LEVEL"), value: "info", to: &override)
        try PerGameSettings.apply(.dll("d3d11"), value: "n, b", to: &override)
        try PerGameSettings.apply(.dll("dxgi"), value: "d", to: &override)
        try PerGameSettings.apply(.appendArguments, value: "-dx11  -nointro", to: &override)
        try PerGameSettings.apply(.arguments, value: #"["-windowed", "two words"]"#, to: &override)
        XCTAssertEqual(override.graphicsBackend, .dxmt)
        XCTAssertEqual(override.metalHUD, true)
        XCTAssertEqual(override.msync, false)
        XCTAssertEqual(override.env, ["DXMT_LOG_LEVEL": "info"])
        XCTAssertEqual(override.dllOverrides, ["d3d11": "n,b", "dxgi": "d"])
        XCTAssertEqual(override.appendArguments, ["-dx11", "-nointro"])
        XCTAssertEqual(override.arguments, ["-windowed", "two words"])

        XCTAssertThrowsError(try PerGameSettings.apply(.graphicsBackend, value: "vulkan", to: &override))
        XCTAssertThrowsError(try PerGameSettings.apply(.metalHUD, value: "maybe", to: &override))
        XCTAssertThrowsError(try PerGameSettings.apply(.dll("d3d11"), value: "x", to: &override))
        XCTAssertThrowsError(try PerGameSettings.apply(.env("DYLD_INSERT_LIBRARIES"), value: "/x", to: &override))

        try PerGameSettings.apply(.graphicsBackend, value: "auto", to: &override)
        XCTAssertNil(override.graphicsBackend)
        try PerGameSettings.apply(.dll("dxgi"), value: "", to: &override)
        XCTAssertEqual(override.dllOverrides, ["d3d11": "n,b"])
        PerGameSettings.reset(.env("DXMT_LOG_LEVEL"), in: &override)
        XCTAssertNil(override.env)
        PerGameSettings.reset(.appendArguments, in: &override)
        XCTAssertNil(override.appendArguments)
        XCTAssertFalse(PerGameSettings.isEmpty(override))
        PerGameSettings.reset(nil, in: &override)
        XCTAssertTrue(PerGameSettings.isEmpty(override))
    }

    func testStoreUsesCanonicalKeyDropsLegacyKeyAndRewritesRuntimeFile() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let manager = BottleManager(paths: paths)
        let bottleDir = try paths.bottleDirectory(named: "games")
        try FileManager.default.createDirectory(at: bottleDir, withIntermediateDirectories: true)
        let initial = BottleConfig(
            name: "games",
            perGame: ["steam:460920": PerGameOverride(metalHUD: true)]
        )
        try manager.save(initial)

        let loaded = try manager.load(named: "games")
        var override = try XCTUnwrap(PerGameSettings.override(for: "460920", in: loaded))
        try PerGameSettings.apply(.graphicsBackend, value: "dxmt", to: &override)
        try PerGameSettings.apply(.env("OPENWINDOW_FRAME_LOG"), value: "/tmp/frames", to: &override)
        let updated = try PerGameSettings.store(override, for: "460920", bottle: "games", manager: manager, paths: paths)
        XCTAssertNil(updated.perGame["steam:460920"])
        XCTAssertEqual(updated.perGame["460920"]?.graphicsBackend, .dxmt)

        // The runtime file has an app-ID entry the hook can match through SteamAppId.
        let merged = try JSONDecoder().decode(
            CompatDB.self, from: Data(contentsOf: try paths.mergedCompatDBFile(bottle: "games"))
        )
        let entry = try XCTUnwrap(merged.entries.first { $0.id == "per-game:460920" })
        XCTAssertEqual(entry.match.steamAppID, 460920)
        XCTAssertNil(entry.match.exeName)
        XCTAssertEqual(entry.graphicsBackend, .dxmt)
        XCTAssertEqual(entry.env["MTL_HUD_ENABLED"], "1")
        XCTAssertEqual(entry.env["OPENWINDOW_FRAME_LOG"], "/tmp/frames")

        // An empty override removes the key.
        let cleared = try PerGameSettings.store(PerGameOverride(), for: "steam:460920", bottle: "games",
                                                manager: manager, paths: paths)
        XCTAssertTrue(cleared.perGame.isEmpty)
    }

    func testPerGameAppendArgumentsFollowTheDatabaseInTheRuntimeFile() throws {
        let base = CompatDB(entries: [
            CompatEntry(id: "helper", match: CompatMatch(exeName: "helper.exe"), appendArguments: ["--a", "--b"])
        ])
        let bottle = BottleConfig(name: "games", perGame: [
            "helper.exe": PerGameOverride(appendArguments: ["--b", "--c"]),
            "1977530": PerGameOverride(appendArguments: ["-dx11"])
        ])
        let doc = base.mergedForRuntime(bottle: bottle)
        XCTAssertEqual(doc.entries.first { $0.id == "per-game:helper.exe" }?.appendArguments, ["--a", "--b", "--c"])
        let app = try XCTUnwrap(doc.entries.first { $0.id == "per-game:1977530" })
        XCTAssertEqual(app.match.steamAppID, 1977530)
        XCTAssertEqual(app.appendArguments, ["-dx11"])
    }
}
