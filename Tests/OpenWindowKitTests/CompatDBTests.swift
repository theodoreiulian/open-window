import Foundation
import XCTest
@testable import OpenWindowKit

final class CompatDBTests: XCTestCase {
    func testLoadBundledLoadsValidSchemaAndEntries() throws {
        let bundled = try CompatDB.loadBundled()
        XCTAssertEqual(bundled.schemaVersion, 1)
        XCTAssertFalse(bundled.entries.isEmpty)

        let steam = try XCTUnwrap(bundled.resolve(exeName: "steam.exe"))
        XCTAssertEqual(steam.id, "steam-client")
        XCTAssertEqual(steam.dllOverrides["winemenubuilder.exe"], "d")
        XCTAssertNotNil(bundled.resolve(exeName: "steamwebhelper.exe"))
    }

    func testBundledEntriesLeaveMsyncAndAvxToTheBottle() throws {
        // Steam's environment reaches every game it starts, and MSync is a wineserver mode: an
        // entry pinning either one overrode the bottle (AVX stayed on, MSync off made Steam exit).
        let bundled = try CompatDB.loadBundled()
        for entry in bundled.entries {
            XCTAssertNil(entry.msync, entry.id)
            XCTAssertNil(entry.avx, entry.id)
        }
    }

    func testSteepStaysOnD3DMetal() throws {
        // Patched DXMT runs Steep and wins the title screen, but uses more CPU and GPU time per frame and
        // has worse 0.1% lows. The user chose to keep D3DMetal; DXMT stays opt-in. docs/PERF_EXPERIMENTS.md section 9.
        let bundled = try CompatDB.loadBundled()
        let steep = try XCTUnwrap(
            bundled.resolve(exeName: "C:\\Program Files (x86)\\Steam\\steamapps\\common\\Steep\\Steep.exe",
                            steamAppID: 460920)
        )
        XCTAssertEqual(steep.id, "steep-d3dmetal")
        XCTAssertEqual(steep.graphicsBackend, .d3dmetal)
        XCTAssertTrue(steep.env.isEmpty)
        XCTAssertNil(bundled.resolve(exeName: "upc.exe")?.graphicsBackend)
    }

    func testBundledDatabaseURLResolvesAppBundleWithoutCallingFallback() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let appDir = home.appendingPathComponent("Open Window.app", isDirectory: true)
        let resourcesDir = appDir.appendingPathComponent("Contents/Resources", isDirectory: true)
        let macOSDir = appDir.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let expectedURL = resourcesDir.appendingPathComponent(
            "OpenWindow_OpenWindowKit.bundle/Contents/Resources/compatdb.json",
            isDirectory: false
        )

        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: expectedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{\"schemaVersion\":1,\"entries\":[]}".utf8).write(to: expectedURL)

        var fallbackCalls = 0
        let viaResource = CompatDB.bundledDatabaseURL(
            resourceURL: resourcesDir,
            executableURL: nil,
            fallbackModuleURL: {
                fallbackCalls += 1
                return nil
            }
        )
        XCTAssertEqual(viaResource?.standardizedFileURL, expectedURL.standardizedFileURL)
        XCTAssertEqual(fallbackCalls, 0)

        let owExecutable = macOSDir.appendingPathComponent("ow", isDirectory: false)
        let viaExecutableParent = CompatDB.bundledDatabaseURL(
            resourceURL: nil,
            executableURL: owExecutable,
            fallbackModuleURL: {
                fallbackCalls += 1
                return nil
            }
        )
        XCTAssertEqual(viaExecutableParent?.standardizedFileURL, expectedURL.standardizedFileURL)
        XCTAssertEqual(fallbackCalls, 0)

        let viaMacOSResourceFallback = CompatDB.bundledDatabaseURL(
            resourceURL: macOSDir,
            executableURL: owExecutable,
            fallbackModuleURL: {
                fallbackCalls += 1
                return nil
            }
        )
        XCTAssertEqual(viaMacOSResourceFallback?.standardizedFileURL, expectedURL.standardizedFileURL)
        XCTAssertEqual(fallbackCalls, 0)

        let missingBase = home.appendingPathComponent("Missing", isDirectory: true)
        let sentinelFallback = home.appendingPathComponent("fallback-compatdb.json", isDirectory: false)
        let viaFallback = CompatDB.bundledDatabaseURL(
            resourceURL: missingBase,
            executableURL: missingBase.appendingPathComponent("ow", isDirectory: false),
            fallbackModuleURL: {
                fallbackCalls += 1
                return sentinelFallback
            }
        )
        XCTAssertEqual(viaFallback, sentinelFallback)
        XCTAssertEqual(fallbackCalls, 1)
    }

    func testLoadMergesUserOverrideFileAndRejectsInvalidOverride() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)

        // Without user file, returns bundled DB cleanly.
        let baseline = try CompatDB.load(paths: paths)
        XCTAssertNil(baseline.resolve(steamAppID: 570))

        // Write user override file inside Application Support/OpenWindow/compat/compatdb.json.
        try paths.ensureDirectoryExists(paths.compatDirectory)
        let userDB = CompatDB(
            schemaVersion: 2,
            entries: [
                CompatEntry(
                    id: "steam-client",
                    match: CompatMatch(exeName: "steam.exe"),
                    metalHUD: true,
                    env: ["STEAM_USER_TWEAK": "1"],
                    notes: "User tweaked Steam"
                ),
                CompatEntry(
                    id: "dota2",
                    match: CompatMatch(steamAppID: 570),
                    graphicsBackend: .dxvk,
                    msync: false,
                    arguments: ["-dx11"]
                )
            ]
        )
        try JSONEncoder().encode(userDB).write(to: paths.userCompatDBFile)

        let loaded = try CompatDB.load(paths: paths)
        XCTAssertEqual(loaded.schemaVersion, 2)

        let resolvedSteam = try XCTUnwrap(loaded.resolve(exeName: "C:\\Program Files (x86)\\Steam\\STEAM.EXE"))
        XCTAssertEqual(resolvedSteam.metalHUD, true)
        XCTAssertEqual(resolvedSteam.env["STEAM_USER_TWEAK"], "1")
        XCTAssertEqual(resolvedSteam.dllOverrides["winemenubuilder.exe"], "d")
        XCTAssertEqual(resolvedSteam.notes, "User tweaked Steam")

        let resolvedDota = try XCTUnwrap(loaded.resolve(steamAppID: 570))
        XCTAssertEqual(resolvedDota.graphicsBackend, .dxvk)
        XCTAssertEqual(resolvedDota.msync, false)
        XCTAssertEqual(resolvedDota.arguments, ["-dx11"])

        // Invalid JSON throws compatDBInvalid.
        try Data("{broken json".utf8).write(to: paths.userCompatDBFile)
        XCTAssertThrowsError(try CompatDB.load(paths: paths)) { error in
            guard case .compatDBInvalid = error as? OpenWindowError else {
                return XCTFail("Expected compatDBInvalid, got \(error)")
            }
        }

        // Unsupported schemaVersion < 1 throws compatDBInvalid.
        try JSONEncoder().encode(CompatDB(schemaVersion: 0, entries: [])).write(to: paths.userCompatDBFile)
        XCTAssertThrowsError(try CompatDB.load(paths: paths)) { error in
            guard case .compatDBInvalid = error as? OpenWindowError else {
                return XCTFail("Expected compatDBInvalid, got \(error)")
            }
        }
    }

    func testMergedRulesForScalarsDictsArgumentsAndAppending() {
        let base = CompatDB(
            schemaVersion: 1,
            entries: [
                CompatEntry(
                    id: "e1",
                    match: CompatMatch(exeName: "game.exe"),
                    graphicsBackend: .dxmt,
                    msync: true,
                    avx: true,
                    metalHUD: false,
                    retina: false,
                    env: ["KEEP": "base", "OVERRIDE": "base"],
                    dllOverrides: ["d3d11": "n,b", "xinput1_3": "b"],
                    arguments: ["-baseArg"],
                    notes: "Base note"
                ),
                CompatEntry(
                    id: "e2",
                    match: CompatMatch(steamAppID: 730),
                    arguments: ["-novid"],
                    notes: "CS2 base"
                )
            ]
        )

        let override = CompatDB(
            schemaVersion: 3,
            entries: [
                CompatEntry(
                    id: "e1",
                    match: CompatMatch(exeName: nil, steamAppID: 999),
                    graphicsBackend: .d3dmetal,
                    msync: nil, // should keep base true
                    avx: false,
                    metalHUD: true,
                    retina: nil, // should keep base false
                    env: ["OVERRIDE": "new", "ADDED": "yes"],
                    dllOverrides: ["xinput1_3": "n", "dxgi": "n"],
                    arguments: [], // empty keeps base arguments
                    notes: "Updated note"
                ),
                CompatEntry(
                    id: "e2",
                    match: CompatMatch(steamAppID: 730),
                    arguments: ["-vulkan"], // non-empty appends
                    notes: nil // nil keeps base note
                ),
                CompatEntry(
                    id: "e3-new",
                    match: CompatMatch(steamAppID: 440),
                    graphicsBackend: .dxvk,
                    notes: "TF2"
                )
            ]
        )

        let merged = CompatDB.merged(base: base, override: override)
        XCTAssertEqual(merged.schemaVersion, 3)
        XCTAssertEqual(merged.entries.map(\.id), ["e1", "e2", "e3-new"])

        let e1 = merged.entries[0]
        XCTAssertEqual(e1.match.exeName, "game.exe")
        XCTAssertEqual(e1.match.steamAppID, 999)
        XCTAssertEqual(e1.graphicsBackend, .d3dmetal)
        XCTAssertEqual(e1.msync, true)
        XCTAssertEqual(e1.avx, false)
        XCTAssertEqual(e1.metalHUD, true)
        XCTAssertEqual(e1.retina, false)
        XCTAssertEqual(e1.env, ["KEEP": "base", "OVERRIDE": "new", "ADDED": "yes"])
        XCTAssertEqual(e1.dllOverrides, ["d3d11": "n,b", "xinput1_3": "n", "dxgi": "n"])
        XCTAssertEqual(e1.arguments, ["-baseArg"])
        XCTAssertEqual(e1.notes, "Updated note")

        let e2 = merged.entries[1]
        XCTAssertEqual(e2.arguments, ["-novid", "-vulkan"])
        XCTAssertEqual(e2.notes, "CS2 base")

        let e3 = merged.entries[2]
        XCTAssertEqual(e3.graphicsBackend, .dxvk)
        XCTAssertEqual(e3.notes, "TF2")
    }

    func testResolveSpecificityPrecedenceExeOnlyLtAppIDOnlyLtExePlusAppID() throws {
        // Put entries in reverse specificity order in the array to prove specificity beats declaration order.
        let db = CompatDB(
            schemaVersion: 1,
            entries: [
                CompatEntry(
                    id: "combined",
                    match: CompatMatch(exeName: "launcher.exe", steamAppID: 570),
                    graphicsBackend: .d3dmetal,
                    env: ["TIER": "combined", "COMBINED_ONLY": "yes"],
                    dllOverrides: ["d3d12": "n"]
                ),
                CompatEntry(
                    id: "appid-only",
                    match: CompatMatch(steamAppID: 570),
                    graphicsBackend: .dxvk,
                    msync: false,
                    env: ["TIER": "appid", "APPID_ONLY": "yes"],
                    dllOverrides: ["d3d12": "b", "d3d11": "n"]
                ),
                CompatEntry(
                    id: "exe-only-1",
                    match: CompatMatch(exeName: "LAUNCHER.EXE"),
                    graphicsBackend: .wined3d,
                    avx: false,
                    env: ["TIER": "exe1", "EXE_ONLY": "1"],
                    dllOverrides: ["d3d11": "b"]
                ),
                CompatEntry(
                    id: "exe-only-2",
                    match: CompatMatch(exeName: "launcher.exe"),
                    env: ["TIER": "exe2", "EXE_ONLY": "2"]
                )
            ]
        )

        // Exe-only match: later entry in same tier wins.
        let exeOnly = try XCTUnwrap(db.resolve(exeName: "C:\\Games\\Dota\\Launcher.exe", steamAppID: nil))
        XCTAssertEqual(exeOnly.graphicsBackend, .wined3d)
        XCTAssertEqual(exeOnly.avx, false)
        XCTAssertEqual(exeOnly.env["TIER"], "exe2")
        XCTAssertEqual(exeOnly.env["EXE_ONLY"], "2")

        // AppID-only match beats exe-only match.
        let appIDOnly = try XCTUnwrap(db.resolve(exeName: "other.exe", steamAppID: 570))
        XCTAssertEqual(appIDOnly.graphicsBackend, .dxvk)
        XCTAssertEqual(appIDOnly.msync, false)
        XCTAssertEqual(appIDOnly.env["TIER"], "appid")

        // Combined exe + appID beats both appID-only and exe-only.
        let combined = try XCTUnwrap(db.resolve(exeName: "bin/win64/launcher.exe", steamAppID: 570))
        XCTAssertEqual(combined.graphicsBackend, .d3dmetal)
        XCTAssertEqual(combined.msync, false)
        XCTAssertEqual(combined.avx, false)
        XCTAssertEqual(combined.env["TIER"], "combined")
        XCTAssertEqual(combined.env["EXE_ONLY"], "2")
        XCTAssertEqual(combined.env["APPID_ONLY"], "yes")
        XCTAssertEqual(combined.env["COMBINED_ONLY"], "yes")
        XCTAssertEqual(combined.dllOverrides["d3d11"], "n")
        XCTAssertEqual(combined.dllOverrides["d3d12"], "n")

        // Unmatched returns nil.
        XCTAssertNil(db.resolve(exeName: nil, steamAppID: nil))
        XCTAssertNil(db.resolve(exeName: "   ", steamAppID: nil))
        XCTAssertNil(db.resolve(exeName: "unknown.exe", steamAppID: 99999))
    }

    func testMergedForRuntimeOrdersPerGameThenUserThenRemainingBundled() throws {
        let base = CompatDB(
            schemaVersion: 1,
            entries: [
                CompatEntry(
                    id: "steam-client",
                    match: CompatMatch(exeName: "steam.exe"),
                    graphicsBackend: .dxmt,
                    msync: true,
                    avx: true,
                    dllOverrides: ["winemenubuilder.exe": "d"]
                ),
                CompatEntry(
                    id: "combined-entry",
                    match: CompatMatch(exeName: "Game.exe", steamAppID: 123),
                    graphicsBackend: .dxmt,
                    msync: true,
                    avx: false,
                    metalHUD: true,
                    env: ["MTL_HUD_ENABLED": "0", "CUSTOM_KEY": "val"],
                    dllOverrides: ["d3d11": "n,b"],
                    arguments: ["-dx12"],
                    notes: "Explicit MTL_HUD_ENABLED wins over scalar metalHUD"
                ),
                CompatEntry(
                    id: "minimal-entry",
                    match: CompatMatch(exeName: "helper.exe"),
                    notes: nil
                )
            ]
        )

        let userOverride = CompatDB(
            schemaVersion: 2,
            entries: [
                CompatEntry(
                    id: "steam-client",
                    match: CompatMatch(exeName: "steam.exe"),
                    metalHUD: true,
                    env: ["USER_STEAM": "1"]
                ),
                CompatEntry(
                    id: "user-game-override",
                    match: CompatMatch(exeName: "Game.exe"),
                    graphicsBackend: .dxvk,
                    env: ["USER_GAME": "1"]
                )
            ]
        )

        let bottle = BottleConfig(
            name: "test-bottle",
            perGame: [
                "570": PerGameOverride(
                    graphicsBackend: .dxvk,
                    msync: false,
                    avx: true,
                    metalHUD: false,
                    retina: true,
                    dllOverrides: ["dxgi": "n"],
                    env: ["DOTA_ARG": "1"],
                    arguments: ["-dx11"]
                ),
                "Launcher.exe": PerGameOverride(
                    graphicsBackend: .wined3d,
                    dllOverrides: ["d3d9": "b"],
                    env: ["LAUNCHER": "yes"],
                    arguments: ["-windowed"]
                ),
                "steam:730": PerGameOverride(
                    graphicsBackend: .d3dmetal,
                    metalHUD: true,
                    env: ["CS2": "1"]
                )
            ]
        )

        let doc = base.mergedForRuntime(bottle: bottle, userOverride: userOverride)
        XCTAssertEqual(doc.schemaVersion, 1)
        // 3 perGame + 2 user (steam-client overlaid, user-game-override) + 2 remaining base (combined-entry, minimal-entry)
        XCTAssertEqual(doc.entries.count, 7)

        // 1. Bottle perGame entries come FIRST, sorted by key: "570", "Launcher.exe", "steam:730".
        let app570 = doc.entries[0]
        XCTAssertEqual(app570.match, CompatMatch(exeName: nil, steamAppID: 570))
        XCTAssertEqual(app570.graphicsBackend, .dxvk)
        XCTAssertEqual(app570.msync, false)
        XCTAssertEqual(app570.avx, true)
        XCTAssertEqual(app570.metalHUD, false)
        XCTAssertEqual(app570.retina, true)
        XCTAssertEqual(app570.env, ["DOTA_ARG": "1", "MTL_HUD_ENABLED": "0"])
        XCTAssertNil(app570.env["ROSETTA_ADVERTISE_AVX"])
        XCTAssertNil(app570.env["WINEMSYNC"])
        XCTAssertEqual(app570.dllOverrides, ["dxgi": "n"])
        XCTAssertEqual(app570.arguments, ["-dx11"])

        let launcher = doc.entries[1]
        XCTAssertEqual(launcher.match, CompatMatch(exeName: "Launcher.exe", steamAppID: nil))
        XCTAssertEqual(launcher.graphicsBackend, .wined3d)
        XCTAssertEqual(launcher.env, ["LAUNCHER": "yes"])
        XCTAssertEqual(launcher.dllOverrides, ["d3d9": "b"])
        XCTAssertEqual(launcher.arguments, ["-windowed"])

        let app730 = doc.entries[2]
        XCTAssertEqual(app730.match, CompatMatch(exeName: nil, steamAppID: 730))
        XCTAssertEqual(app730.graphicsBackend, .d3dmetal)
        XCTAssertEqual(app730.metalHUD, true)
        XCTAssertEqual(app730.env, ["CS2": "1", "MTL_HUD_ENABLED": "1"])

        // 2. User entries come next (overlaid onto matching base IDs or ahead of remaining base defaults).
        let userSteam = doc.entries[3]
        XCTAssertEqual(userSteam.id, "steam-client")
        XCTAssertEqual(userSteam.match.exeName, "steam.exe")
        XCTAssertEqual(userSteam.graphicsBackend, .dxmt)
        XCTAssertEqual(userSteam.env, ["USER_STEAM": "1", "MTL_HUD_ENABLED": "1"])
        XCTAssertEqual(userSteam.dllOverrides, ["winemenubuilder.exe": "d"])

        let userGame = doc.entries[4]
        XCTAssertEqual(userGame.id, "user-game-override")
        XCTAssertEqual(userGame.match.exeName, "Game.exe")
        XCTAssertEqual(userGame.graphicsBackend, .dxvk)

        // 3. Remaining base entries come LAST (no duplicate steam-client).
        XCTAssertEqual(doc.entries[5].id, "combined-entry")
        XCTAssertEqual(doc.entries[5].env["MTL_HUD_ENABLED"], "0")
        XCTAssertEqual(doc.entries[6].id, "minimal-entry")
        XCTAssertTrue(doc.entries[6].env.isEmpty)
    }

    func testWriteMergedWritesCompatDBSchemaV1HighestPriorityFirst() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        try paths.ensureDirectoryExists(paths.compatDirectory)

        let userDB = CompatDB(
            schemaVersion: 2,
            entries: [
                CompatEntry(
                    id: "steam-client",
                    match: CompatMatch(exeName: "steam.exe"),
                    metalHUD: true,
                    env: ["USER_STEAM_FLAG": "on"],
                    notes: "User steam overlay"
                ),
                CompatEntry(
                    id: "user-custom-steamwebhelper",
                    match: CompatMatch(exeName: "steamwebhelper.exe"),
                    graphicsBackend: .wined3d,
                    env: ["USER_HELPER": "1"],
                    notes: "User helper ahead of bundled"
                ),
                CompatEntry(
                    id: "user-custom",
                    match: CompatMatch(exeName: "UserGame.exe", steamAppID: 888),
                    graphicsBackend: .dxmt,
                    arguments: ["-novid"],
                    notes: "User custom entry"
                )
            ]
        )
        try JSONEncoder().encode(userDB).write(to: paths.userCompatDBFile)

        let bottle = BottleConfig(
            name: "merged-bottle",
            perGame: [
                "570": PerGameOverride(
                    graphicsBackend: .dxvk,
                    dllOverrides: ["d3d11": "n,b"],
                    env: ["PER_GAME_DOTA": "1"],
                    arguments: ["-dx11"]
                ),
                "MyGame.exe": PerGameOverride(
                    graphicsBackend: .d3dmetal,
                    msync: true,
                    avx: false,
                    metalHUD: true,
                    env: ["PER_GAME_EXE": "yes"]
                ),
                "steam.exe": PerGameOverride(
                    graphicsBackend: .wined3d,
                    env: ["BOTTLE_STEAM": "1"]
                )
            ]
        )

        let writtenURL = try CompatDB.writeMerged(bottle: bottle, paths: paths)
        XCTAssertEqual(writtenURL, try paths.mergedCompatDBFile(bottle: "merged-bottle"))
        XCTAssertTrue(writtenURL.path.hasSuffix("Library/Application Support/OpenWindow/compat/merged/merged-bottle.json"))
        XCTAssertTrue(paths.isContained(writtenURL, within: paths.applicationSupportRoot))

        let data = try Data(contentsOf: writtenURL)
        let rawObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(rawObject["schemaVersion"] as? Int, 1)
        let rawEntries = try XCTUnwrap(rawObject["entries"] as? [[String: Any]])
        XCTAssertFalse(rawEntries.isEmpty)

        let decoded = try JSONDecoder().decode(CompatDB.self, from: data)
        XCTAssertEqual(decoded.schemaVersion, 1)

        // First-match-wins check matching owcompat.c semantics:
        // 1) Bottle perGame steam.exe comes BEFORE user steam-client.
        let firstSteamIdx = try XCTUnwrap(decoded.entries.firstIndex { $0.match.exeName?.caseInsensitiveCompare("steam.exe") == .orderedSame })
        let userSteamIdx = try XCTUnwrap(decoded.entries.firstIndex { $0.id == "steam-client" })
        XCTAssertLessThan(firstSteamIdx, userSteamIdx)
        XCTAssertEqual(decoded.entries[firstSteamIdx].graphicsBackend, .wined3d)
        XCTAssertEqual(decoded.entries[firstSteamIdx].env["BOTTLE_STEAM"], "1")

        // 2) User-added steamwebhelper entry comes BEFORE bundled steamwebhelper default.
        let userHelperIdx = try XCTUnwrap(decoded.entries.firstIndex { $0.id == "user-custom-steamwebhelper" })
        let bundledHelperIdx = try XCTUnwrap(decoded.entries.firstIndex { $0.id == "steamwebhelper" })
        XCTAssertLessThan(userHelperIdx, bundledHelperIdx)
        XCTAssertEqual(decoded.entries[userHelperIdx].graphicsBackend, .wined3d)

        // 3) User overlay on steam-client retains merged fields and bundled defaults.
        let userSteam = decoded.entries[userSteamIdx]
        XCTAssertEqual(userSteam.env["USER_STEAM_FLAG"], "on")
        XCTAssertEqual(userSteam.env["MTL_HUD_ENABLED"], "1")
        XCTAssertEqual(userSteam.dllOverrides["winemenubuilder.exe"], "d")
        XCTAssertEqual(userSteam.notes, "User steam overlay")

        // 4) Per-game entries verify scalar fields & env.
        let dotaEntry = try XCTUnwrap(decoded.entries.first { $0.match.steamAppID == 570 })
        XCTAssertEqual(dotaEntry.graphicsBackend, .dxvk)
        XCTAssertEqual(dotaEntry.env["PER_GAME_DOTA"], "1")
        XCTAssertEqual(dotaEntry.dllOverrides["d3d11"], "n,b")
        XCTAssertEqual(dotaEntry.arguments, ["-dx11"])

        let myGameEntry = try XCTUnwrap(decoded.entries.first { $0.match.exeName == "MyGame.exe" })
        XCTAssertEqual(myGameEntry.graphicsBackend, .d3dmetal)
        XCTAssertEqual(myGameEntry.msync, true)
        XCTAssertEqual(myGameEntry.avx, false)
        XCTAssertEqual(myGameEntry.metalHUD, true)
        XCTAssertEqual(myGameEntry.env["PER_GAME_EXE"], "yes")
        XCTAssertEqual(myGameEntry.env["MTL_HUD_ENABLED"], "1")
        XCTAssertNil(myGameEntry.env["ROSETTA_ADVERTISE_AVX"])

        // 5) Explicit baseDB parameter overrides loading from disk and places perGame first.
        let explicitBase = CompatDB(
            schemaVersion: 1,
            entries: [
                CompatEntry(
                    id: "only-explicit",
                    match: CompatMatch(exeName: "Explicit.exe"),
                    graphicsBackend: .wined3d,
                    notes: "Explicit base"
                )
            ]
        )
        let overwrittenURL = try CompatDB.writeMerged(bottle: bottle, paths: paths, baseDB: explicitBase)
        XCTAssertEqual(overwrittenURL, try paths.mergedCompatDBFile(bottle: "merged-bottle"))
        let overwrittenDoc = try JSONDecoder().decode(CompatDB.self, from: Data(contentsOf: overwrittenURL))
        XCTAssertEqual(overwrittenDoc.schemaVersion, 1)
        XCTAssertEqual(overwrittenDoc.entries.count, 4) // 3 perGame + Explicit.exe
        XCTAssertEqual(overwrittenDoc.entries[0].match.steamAppID, 570)
        XCTAssertEqual(overwrittenDoc.entries[1].match.exeName, "MyGame.exe")
        XCTAssertEqual(overwrittenDoc.entries[2].match.exeName, "steam.exe")
        XCTAssertEqual(overwrittenDoc.entries[3].match.exeName, "Explicit.exe")
        XCTAssertEqual(overwrittenDoc.entries[3].graphicsBackend, .wined3d)
        XCTAssertEqual(overwrittenDoc.entries[3].notes, "Explicit base")
    }

    func testSteamWebHelperAppendArgumentsSurviveBundleMergeAndPerGameOverride() throws {
        let bundled = try CompatDB.loadBundled()
        let helper = try XCTUnwrap(bundled.resolve(exeName: "C:\\Steam\\bin\\cef\\cef.win64\\steamwebhelper.exe"))
        XCTAssertEqual(helper.appendArguments, ["--no-sandbox", "--in-process-gpu", "--disable-gpu"])
        XCTAssertTrue(helper.arguments.isEmpty)
        XCTAssertEqual(bundled.resolve(exeName: "steam.exe")?.appendArguments, [])

        let user = CompatDB(entries: [
            CompatEntry(
                id: "steamwebhelper",
                match: CompatMatch(exeName: "steamwebhelper.exe"),
                appendArguments: ["--in-process-gpu", "--force-device-scale-factor=1"]
            )
        ])
        let bottle = BottleConfig(
            name: "test-bottle",
            perGame: ["steamwebhelper.exe": PerGameOverride(graphicsBackend: .wined3d)]
        )
        let doc = bundled.mergedForRuntime(bottle: bottle, userOverride: user)

        // The runtime hook uses the first entry matching an executable: the per-game entry.
        let first = try XCTUnwrap(doc.entries.first { $0.match.exeName?.lowercased() == "steamwebhelper.exe" })
        XCTAssertEqual(first.id, "per-game:steamwebhelper.exe")
        XCTAssertEqual(first.graphicsBackend, .wined3d)
        XCTAssertEqual(
            first.appendArguments,
            ["--no-sandbox", "--in-process-gpu", "--disable-gpu", "--force-device-scale-factor=1"]
        )

        let data = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(CompatDB.self, from: data)
        XCTAssertEqual(decoded, doc)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rawEntries = try XCTUnwrap(raw["entries"] as? [[String: Any]])
        XCTAssertEqual(rawEntries.first?["appendArguments"] as? [String], first.appendArguments)
    }

    func testUbisoftConnectEnablesICUAndPerGameEntriesKeepDatabaseEnv() throws {
        let bundled = try CompatDB.loadBundled()
        let upc = try XCTUnwrap(
            bundled.resolve(exeName: "C:\\Program Files (x86)\\Ubisoft\\Ubisoft Game Launcher\\upc.exe")
        )
        XCTAssertEqual(upc.id, "ubisoft-connect-icu")
        XCTAssertEqual(upc.env, ["OPENWINDOW_ICU": "1"])
        XCTAssertNil(upc.graphicsBackend)
        XCTAssertEqual(upc.appendArguments, [])

        // A per-game entry for upc.exe comes first in the runtime file, and the hook applies
        // only that entry, so it must carry the database's env under its own values.
        let user = CompatDB(entries: [
            CompatEntry(
                id: "ubisoft-connect-icu",
                match: CompatMatch(exeName: "upc.exe"),
                env: ["UPC_USER": "user"]
            )
        ])
        let bottle = BottleConfig(
            name: "test-bottle",
            perGame: [
                "upc.exe": PerGameOverride(metalHUD: true, env: ["UPC_PER_GAME": "1", "UPC_USER": "per-game"]),
                "Steep.exe": PerGameOverride(env: ["STEEP": "1"])
            ]
        )
        let doc = bundled.mergedForRuntime(bottle: bottle, userOverride: user)

        let first = try XCTUnwrap(doc.entries.first { $0.match.exeName?.lowercased() == "upc.exe" })
        XCTAssertEqual(first.id, "per-game:upc.exe")
        XCTAssertEqual(first.env["OPENWINDOW_ICU"], "1")
        XCTAssertEqual(first.env["UPC_PER_GAME"], "1")
        XCTAssertEqual(first.env["UPC_USER"], "per-game")
        XCTAssertEqual(first.env["MTL_HUD_ENABLED"], "1")

        // Other executables gain nothing from the upc.exe rule.
        let steep = try XCTUnwrap(doc.entries.first { $0.match.exeName?.lowercased() == "steep.exe" })
        XCTAssertEqual(steep.env, ["STEEP": "1"])
        XCTAssertNil(steep.env["OPENWINDOW_ICU"])

        let decoded = try JSONDecoder().decode(CompatDB.self, from: try JSONEncoder().encode(doc))
        XCTAssertEqual(decoded, doc)
    }
}
