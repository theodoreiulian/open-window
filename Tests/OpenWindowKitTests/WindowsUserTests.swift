import Foundation
import XCTest
@testable import OpenWindowKit

final class WindowsUserTests: XCTestCase {
    func testNewBottlesUseNeutralUserAndPersistIt() throws {
        let config = BottleConfig(name: "fresh")
        XCTAssertEqual(config.windowsUser, "user")
        XCTAssertEqual(config.effectiveWindowsUser(hostUser: "alice"), "user")

        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any]
        XCTAssertEqual(json?["windowsUser"] as? String, "user")
        XCTAssertEqual(try JSONDecoder().decode(BottleConfig.self, from: JSONEncoder().encode(config)), config)
    }

    func testExistingBottlesKeepTheirName() throws {
        let legacy = Data(#"{"name":"steam","schemaVersion":1,"graphicsBackend":"auto"}"#.utf8)
        let decoded = try JSONDecoder().decode(BottleConfig.self, from: legacy)
        XCTAssertNil(decoded.windowsUser)
        XCTAssertEqual(decoded.effectiveWindowsUser(hostUser: "alice"), "alice")
        XCTAssertEqual(decoded.effectiveWindowsUser(hostUser: "../bad"), "user")
        let reencoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any]
        XCTAssertNil(reencoded?["windowsUser"], "re-saving a legacy bottle must not change its name")

        let stored = try JSONDecoder().decode(
            BottleConfig.self,
            from: Data(#"{"name":"steam","windowsUser":"gamer"}"#.utf8)
        )
        XCTAssertEqual(stored.effectiveWindowsUser(hostUser: "alice"), "gamer")
        XCTAssertEqual(BottleConfig(name: "x", windowsUser: "../evil").effectiveWindowsUser(hostUser: "alice"), "alice")
    }

    func testLaunchEnvironmentUsesBottleUser() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeSyntheticRuntime(at: home.appendingPathComponent("runtime"))
        let bottleDir = try paths.bottleDirectory(named: "steam")

        let fresh = WineEnvironment.build(
            bottle: BottleConfig(name: "steam"), bottleDirectory: bottleDir, runtime: runtime, paths: paths
        )
        XCTAssertEqual(fresh["USER"], "user")

        let named = WineEnvironment.build(
            bottle: BottleConfig(name: "steam", windowsUser: "gamer"),
            bottleDirectory: bottleDir, runtime: runtime, paths: paths
        )
        XCTAssertEqual(named["USER"], "gamer")

        let legacy = BottleConfig(name: "steam", windowsUser: nil)
        let legacyEnv = WineEnvironment.build(bottle: legacy, bottleDirectory: bottleDir, runtime: runtime, paths: paths)
        XCTAssertEqual(legacyEnv["USER"], legacy.effectiveWindowsUser())

        let explicit = WineEnvironment.build(
            bottle: BottleConfig(name: "steam"), bottleDirectory: bottleDir, runtime: runtime, paths: paths,
            user: "tester"
        )
        XCTAssertEqual(explicit["USER"], "tester")
    }

    func testCreateStoresUserAndBuildsItsProfile() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let manager = BottleManager(paths: paths)
        let recordUser = """
        #!/bin/sh
        if [ "$1" = "wineboot" ]; then
          printf '%s' "$USER" > "$WINEPREFIX/wineboot_user.txt"
          printf '%s' "${OW_WINDOWS_USER-unset}" > "$WINEPREFIX/wineboot_ow_windows_user.txt"
        fi
        exit 0
        """
        let runtime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("rt"),
            wineScriptBody: recordUser
        )

        let created = try await manager.create(name: "fresh", runtime: runtime)
        XCTAssertEqual(created.windowsUser, "user")
        let bottleDir = try paths.bottleDirectory(named: "fresh")
        XCTAssertEqual(try String(contentsOf: bottleDir.appendingPathComponent("wineboot_user.txt"), encoding: .utf8), "user")
        // wineboot must see the name too: it creates the runtime's profile folder C:\users\<name>.
        XCTAssertEqual(
            try String(contentsOf: bottleDir.appendingPathComponent("wineboot_ow_windows_user.txt"), encoding: .utf8),
            "user"
        )
        let saved = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: try paths.bottleConfigFile(named: "fresh"))) as? [String: Any]
        )
        XCTAssertEqual(saved["windowsUser"] as? String, "user")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: bottleDir.appendingPathComponent("drive_c/users/user/Documents").path,
            isDirectory: &isDirectory
        ))
        XCTAssertTrue(isDirectory.boolValue)

        let supplied = try await manager.create(
            name: "supplied", runtime: runtime, initialConfig: BottleConfig(name: "supplied", windowsUser: nil)
        )
        XCTAssertEqual(supplied.windowsUser, "user")

        do {
            _ = try await manager.create(
                name: "invalid", runtime: runtime, initialConfig: BottleConfig(name: "invalid", windowsUser: "../evil")
            )
            XCTFail("Expected invalid windowsUser to be rejected")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .invalidBottleName("../evil"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottleDirectory(named: "invalid").path))

        // A path-safe name the runtime would ignore (it falls back to crossover) is rejected too.
        do {
            _ = try await manager.create(
                name: "spaced", runtime: runtime, initialConfig: BottleConfig(name: "spaced", windowsUser: "John Smith")
            )
            XCTFail("Expected a runtime-invalid windowsUser to be rejected")
        } catch let error as OpenWindowError {
            guard case .invalidSettingValue(let key, let value, _) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(key, "windowsUser")
            XCTAssertEqual(value, "John Smith")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottleDirectory(named: "spaced").path))
    }

    func testRuntimeWindowsUserRules() {
        for valid in ["user", "gamer", "a.b_c-1", String(repeating: "x", count: 20), ".hidden", "-"] {
            XCTAssertTrue(BottleConfig.isValidRuntimeWindowsUser(valid), valid)
        }
        for invalid in ["", String(repeating: "x", count: 21), "John Smith", "caf\u{e9}", "...", ".", "a/b", "a\\b", "tab\t"] {
            XCTAssertFalse(BottleConfig.isValidRuntimeWindowsUser(invalid), invalid)
        }
    }

    /// Legacy bottles (no windowsUser) leave OW_WINDOWS_USER unset, so the runtime keeps C:\users\crossover.
    func testOWWindowsUserIsExportedOnlyForStoredValidNames() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeSyntheticRuntime(at: home.appendingPathComponent("runtime"))
        let bottleDir = try paths.bottleDirectory(named: "steam")
        func build(_ bottle: BottleConfig) -> [String: String] {
            WineEnvironment.build(bottle: bottle, bottleDirectory: bottleDir, runtime: runtime, paths: paths)
        }

        XCTAssertEqual(build(BottleConfig(name: "steam"))["OW_WINDOWS_USER"], "user")
        XCTAssertEqual(build(BottleConfig(name: "steam", windowsUser: "gamer"))["OW_WINDOWS_USER"], "gamer")

        let legacy = try JSONDecoder().decode(BottleConfig.self, from: Data(#"{"name":"steam"}"#.utf8))
        XCTAssertNil(legacy.windowsUser)
        XCTAssertNil(legacy.runtimeWindowsUser)
        XCTAssertNil(build(legacy)["OW_WINDOWS_USER"])

        let ignoredByRuntime = BottleConfig(name: "steam", windowsUser: "John Smith")
        XCTAssertNil(ignoredByRuntime.runtimeWindowsUser)
        XCTAssertNil(build(ignoredByRuntime)["OW_WINDOWS_USER"])
    }
}
