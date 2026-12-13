import Darwin
import Foundation
import XCTest
@testable import OpenWindowKit

final class BottleTests: XCTestCase {
    func testBottleConfigCodableRoundTripAndPerGameLookup() throws {
        let shared = URL(fileURLWithPath: "/tmp/shared-games", isDirectory: true)
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let updated = Date(timeIntervalSince1970: 1_700_000_123)

        let original = BottleConfig(
            schemaVersion: 1,
            name: "steam-main",
            windowsVersion: "win11",
            graphicsBackend: .d3dmetal,
            msync: false,
            avx: false,
            metalHUD: true,
            retina: true,
            sharedFolder: shared,
            dllOverrides: ["winemenubuilder.exe": "d", "d3d11": "n,b"],
            env: ["DXMT_HUD": "1", "STEAM_COMPAT": "yes"],
            perGame: [
                "game.exe": PerGameOverride(
                    graphicsBackend: .dxvk,
                    msync: true,
                    avx: true,
                    metalHUD: false,
                    retina: false,
                    dllOverrides: ["dxgi": "n"],
                    env: ["EXEVAR": "1", "SHARED": "exe"],
                    arguments: ["-windowed"]
                ),
                "570": PerGameOverride(
                    graphicsBackend: .dxmt,
                    metalHUD: true,
                    env: ["SHARED": "appid", "APPVAR": "2"],
                    arguments: ["-dx11"]
                )
            ],
            createdAt: created,
            updatedAt: updated
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(BottleConfig.self, from: data)

        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.name, "steam-main")
        XCTAssertEqual(decoded.windowsVersion, "win11")
        XCTAssertEqual(decoded.graphicsBackend, .d3dmetal)
        XCTAssertEqual(decoded.msync, false)
        XCTAssertEqual(decoded.avx, false)
        XCTAssertEqual(decoded.metalHUD, true)
        XCTAssertEqual(decoded.retina, true)
        XCTAssertEqual(decoded.sharedFolder, shared)
        XCTAssertEqual(decoded.dllOverrides, original.dllOverrides)
        XCTAssertEqual(decoded.env, original.env)
        XCTAssertEqual(decoded.perGame, original.perGame)

        // When both exeName and steamAppID match, steamAppID takes precedence while merging dicts.
        let combined = try XCTUnwrap(decoded.perGameOverride(exeName: "C:\\Games\\GAME.EXE", steamAppID: 570))
        XCTAssertEqual(combined.graphicsBackend, .dxmt)
        XCTAssertEqual(combined.metalHUD, true)
        XCTAssertEqual(combined.msync, true)
        XCTAssertEqual(combined.env?["EXEVAR"], "1")
        XCTAssertEqual(combined.env?["SHARED"], "appid")
        XCTAssertEqual(combined.env?["APPVAR"], "2")
        XCTAssertEqual(combined.arguments, ["-dx11"])
    }

    func testSafetyPostProcessingSanitizesDrivesShellFoldersAndSharedFolder() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let manager = BottleManager(paths: paths)

        let bottleDir = try paths.bottleDirectory(named: "safe-test")
        let dosdevices = try paths.bottleDosDevices(named: "safe-test")
        let driveC = try paths.bottleDriveC(named: "safe-test")
        let userDir = driveC.appendingPathComponent("users/tester", isDirectory: true)
        let outsideHost = home.appendingPathComponent("RealHostHome", isDirectory: true)
        let sharedDir = home.appendingPathComponent("SharedMods", isDirectory: true)

        try paths.ensureDirectoryExists(dosdevices)
        try paths.ensureDirectoryExists(userDir)
        try FileManager.default.createDirectory(at: outsideHost, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)

        // Case 1: Broken symlinks at dosdevices/y: and dosdevices/z:, plus symlinks for shell folders pointing outside bottle.
        try FileManager.default.createSymbolicLink(
            atPath: dosdevices.appendingPathComponent("y:").path,
            withDestinationPath: "/nonexistent/openwindow/host_home"
        )
        try FileManager.default.createSymbolicLink(
            atPath: dosdevices.appendingPathComponent("z:").path,
            withDestinationPath: "/nonexistent/openwindow/host_root"
        )

        let shellSymlinks = [
            "Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos",
            "My Documents", "My Music", "My Pictures", "My Videos"
        ]
        for folder in shellSymlinks {
            let linkPath = userDir.appendingPathComponent(folder).path
            if folder == "My Documents" {
                try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: "/nonexistent/docs")
            } else {
                try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: outsideHost.path)
            }
        }

        // Also place a symlinked user profile inside drive_c/users/ to verify user-dir sanitization.
        let symlinkedUser = driveC.appendingPathComponent("users/aliased", isDirectory: true)
        try FileManager.default.createSymbolicLink(atPath: symlinkedUser.path, withDestinationPath: outsideHost.path)

        var config = BottleConfig(
            name: "safe-test",
            sharedFolder: sharedDir,
            dllOverrides: ["winemenubuilder.exe": "n"]
        )
        try manager.applySafetyPostProcessing(bottleDirectory: bottleDir, config: &config)
        try manager.save(config)

        var st = stat()
        // Both y: and z: removed (including broken symlinks).
        XCTAssertNotEqual(lstat(dosdevices.appendingPathComponent("y:").path, &st), 0)
        XCTAssertNotEqual(lstat(dosdevices.appendingPathComponent("z:").path, &st), 0)

        // winemenubuilder.exe=d forced.
        XCTAssertEqual(config.dllOverrides["winemenubuilder.exe"], "d")

        // All shell folders under both real and formerly-symlinked user profiles are real directories inside bottle.
        for profile in [userDir, symlinkedUser] {
            for folder in shellSymlinks {
                let target = profile.appendingPathComponent(folder)
                if ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos"].contains(folder) || profile == userDir {
                    XCTAssertEqual(lstat(target.path, &st), 0, "Missing \(target.path)")
                    XCTAssertEqual(st.st_mode & S_IFMT, S_IFDIR, "Expected real directory at \(target.path)")
                    XCTAssertTrue(paths.isContained(target, within: bottleDir))
                }
            }
        }

        // sharedFolder mapped to dosdevices/s: (never z:).
        let sDrivePath = dosdevices.appendingPathComponent("s:").path
        XCTAssertEqual(lstat(sDrivePath, &st), 0)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: sDrivePath), sharedDir.path)

        // Case 2: Y: pointing to home and Z: pointing to '/' are both removed and clearing sharedFolder unmaps s:.
        try FileManager.default.createSymbolicLink(atPath: dosdevices.appendingPathComponent("Y:").path, withDestinationPath: home.path)
        try FileManager.default.createSymbolicLink(atPath: dosdevices.appendingPathComponent("Z:").path, withDestinationPath: "/")
        _ = try manager.setSetting(bottle: "safe-test", key: "sharedFolder", value: "none")

        XCTAssertNotEqual(lstat(dosdevices.appendingPathComponent("Y:").path, &st), 0)
        XCTAssertNotEqual(lstat(dosdevices.appendingPathComponent("Z:").path, &st), 0)
        XCTAssertNotEqual(lstat(sDrivePath, &st), 0)
        XCTAssertNil(try manager.load(named: "safe-test").sharedFolder)

        // Broken symlinks at uppercase Y: and Z: are also removed.
        try FileManager.default.createSymbolicLink(
            atPath: dosdevices.appendingPathComponent("Y:").path,
            withDestinationPath: "/nonexistent/openwindow/upper_y"
        )
        try FileManager.default.createSymbolicLink(
            atPath: dosdevices.appendingPathComponent("Z:").path,
            withDestinationPath: "/nonexistent/openwindow/upper_z"
        )
        try manager.applySafetyPostProcessing(bottleDirectory: bottleDir, config: &config)
        XCTAssertNotEqual(lstat(dosdevices.appendingPathComponent("Y:").path, &st), 0)
        XCTAssertNotEqual(lstat(dosdevices.appendingPathComponent("Z:").path, &st), 0)

        // Case 3: Empty drive_c/users/ falls back to creating a default user dir with all 6 core shell folders.
        let emptyUsersBottle = try paths.bottleDirectory(named: "empty-users")
        try paths.ensureDirectoryExists(emptyUsersBottle)
        var emptyConfig = BottleConfig(name: "empty-users")
        try manager.applySafetyPostProcessing(bottleDirectory: emptyUsersBottle, config: &emptyConfig)

        let usersRoot = try paths.bottleDriveC(named: "empty-users").appendingPathComponent("users", isDirectory: true)
        let createdProfiles = try FileManager.default.contentsOfDirectory(at: usersRoot, includingPropertiesForKeys: nil)
        XCTAssertEqual(createdProfiles.count, 1)
        let profile = try XCTUnwrap(createdProfiles.first)
        for core in ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos"] {
            let folder = profile.appendingPathComponent(core)
            XCTAssertEqual(lstat(folder.path, &st), 0)
            XCTAssertEqual(st.st_mode & S_IFMT, S_IFDIR)
        }
    }

    func testBottleCRUDSettingsRollbackAndFileLockContention() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let manager = BottleManager(paths: paths)

        // 1. Rollback on failed wineboot -i cleans up partial bottle dir and logs dir.
        let failingRuntime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("fail-rt"),
            targetCommand: "/usr/bin/false"
        )
        do {
            _ = try await manager.create(name: "broken-boot", runtime: failingRuntime)
            XCTFail("Expected create to throw when wineboot fails")
        } catch let error as OpenWindowError {
            guard case let .processExitedWithError(exe, code, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(exe, "wineboot")
            XCTAssertNotEqual(code, 0)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottleDirectory(named: "broken-boot").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottleLogsDirectory(named: "broken-boot").path))

        // 2. Successful create with a fake wineboot that creates dosdevices/y: + z: -> verify safety cleanup ran,
        //    wineboot ran with OW_GRAPHICS_BACKEND=wined3d and OW_COMPATDB unset, and compat/merged.json was written.
        let bootScript = """
        #!/bin/sh
        if [ "$1" = "wineboot" ] && [ "$2" = "-i" ]; then
          mkdir -p "$WINEPREFIX/dosdevices" "$WINEPREFIX/drive_c/users/tester"
          ln -s "$HOME" "$WINEPREFIX/dosdevices/y:"
          ln -s / "$WINEPREFIX/dosdevices/z:"
          ln -s /tmp "$WINEPREFIX/drive_c/users/tester/Desktop"
          echo "$@" > "$WINEPREFIX/wineboot_args.txt"
          printf 'backend=%s\\n' "${OW_GRAPHICS_BACKEND:-UNSET}" > "$WINEPREFIX/wineboot_env.txt"
          printf 'compatdb=%s\\n' "${OW_COMPATDB:-UNSET}" >> "$WINEPREFIX/wineboot_env.txt"
          exit 0
        fi
        exit 0
        """
        let okRuntime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("ok-rt"),
            wineScriptBody: bootScript
        )

        let created = try await manager.create(
            name: "alpha",
            runtime: okRuntime,
            initialConfig: BottleConfig(
                name: "alpha",
                graphicsBackend: .dxmt,
                dllOverrides: ["winemenubuilder.exe": "n"],
                perGame: [
                    "bootcheck.exe": PerGameOverride(
                        graphicsBackend: .dxmt,
                        env: ["BOOT_CHECK": "1"]
                    )
                ]
            )
        )
        XCTAssertEqual(created.name, "alpha")
        XCTAssertEqual(created.dllOverrides["winemenubuilder.exe"], "d")

        let alphaDir = try paths.bottleDirectory(named: "alpha")
        let bootArgs = try String(contentsOf: alphaDir.appendingPathComponent("wineboot_args.txt"), encoding: .utf8)
        XCTAssertEqual(bootArgs.trimmingCharacters(in: .whitespacesAndNewlines), "wineboot -i")

        let bootEnv = try String(contentsOf: alphaDir.appendingPathComponent("wineboot_env.txt"), encoding: .utf8)
        XCTAssertEqual(bootEnv, "backend=wined3d\ncompatdb=UNSET\n")

        XCTAssertTrue(FileManager.default.fileExists(atPath: try paths.mergedCompatDBFile(bottle: "alpha").path))
        let mergedDB = try JSONDecoder().decode(
            CompatDB.self,
            from: Data(contentsOf: paths.mergedCompatDBFile(bottle: "alpha"))
        )
        XCTAssertEqual(mergedDB.schemaVersion, 1)
        XCTAssertTrue(mergedDB.entries.contains { $0.match.exeName == "steam.exe" })
        let bootCheckIndex = try XCTUnwrap(mergedDB.entries.firstIndex { $0.match.exeName == "bootcheck.exe" })
        let steamIndex = try XCTUnwrap(mergedDB.entries.firstIndex { $0.match.exeName == "steam.exe" })
        XCTAssertLessThan(bootCheckIndex, steamIndex)
        let bootCheckEntry = mergedDB.entries[bootCheckIndex]
        XCTAssertEqual(bootCheckEntry.graphicsBackend, .dxmt)
        XCTAssertEqual(bootCheckEntry.env["BOOT_CHECK"], "1")

        var st = stat()
        XCTAssertNotEqual(lstat(alphaDir.appendingPathComponent("dosdevices/y:").path, &st), 0)
        XCTAssertNotEqual(lstat(alphaDir.appendingPathComponent("dosdevices/z:").path, &st), 0)
        XCTAssertEqual(lstat(alphaDir.appendingPathComponent("drive_c/users/tester/Desktop").path, &st), 0)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFDIR)

        // Duplicate create rejected.
        do {
            _ = try await manager.create(name: "alpha", runtime: okRuntime)
            XCTFail("Expected bottleAlreadyExists")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .bottleAlreadyExists("alpha"))
        }

        // Create second bottle to check list sorting.
        _ = try await manager.create(name: "gamma", runtime: okRuntime)
        XCTAssertEqual(try manager.list().map(\.name), ["alpha", "gamma"])

        // setSetting coverage and validation.
        let shared = home.appendingPathComponent("MyShare", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)

        _ = try manager.setSetting(bottle: "alpha", key: "windowsVersion", value: "win11")
        _ = try manager.setSetting(bottle: "alpha", key: "backend", value: "dxvk")
        _ = try manager.setSetting(bottle: "alpha", key: "msync", value: "false")
        _ = try manager.setSetting(bottle: "alpha", key: "avx", value: "no")
        _ = try manager.setSetting(bottle: "alpha", key: "metalHUD", value: "1")
        _ = try manager.setSetting(bottle: "alpha", key: "retina", value: "yes")
        _ = try manager.setSetting(bottle: "alpha", key: "sharedFolder", value: shared.path)
        _ = try manager.setSetting(bottle: "alpha", key: "env.TEST_KEY", value: "42")
        let updated = try manager.setSetting(bottle: "alpha", key: "dll.d3d11", value: "n")

        XCTAssertEqual(updated.windowsVersion, "win11")
        XCTAssertEqual(updated.graphicsBackend, .dxvk)
        XCTAssertFalse(updated.msync)
        XCTAssertFalse(updated.avx)
        XCTAssertTrue(updated.metalHUD)
        XCTAssertTrue(updated.retina)
        XCTAssertEqual(updated.sharedFolder, shared.standardizedFileURL)
        XCTAssertEqual(updated.env["TEST_KEY"], "42")
        XCTAssertEqual(updated.dllOverrides["d3d11"], "n")

        XCTAssertThrowsError(try manager.setSetting(bottle: "alpha", key: "unknown", value: "x")) { error in
            XCTAssertEqual(error as? OpenWindowError, .invalidSettingKey("unknown"))
        }
        XCTAssertThrowsError(try manager.setSetting(bottle: "alpha", key: "env.DYLD_INSERT_LIBRARIES", value: "/evil")) { error in
            XCTAssertEqual(error as? OpenWindowError, .invalidSettingKey("env.DYLD_INSERT_LIBRARIES"))
        }
        XCTAssertThrowsError(try manager.setSetting(bottle: "alpha", key: "dll.winemenubuilder.exe", value: "n"))
        XCTAssertThrowsError(try manager.setSetting(bottle: "alpha", key: "msync", value: "maybe"))
        XCTAssertThrowsError(try manager.setSetting(bottle: "alpha", key: "backend", value: "vulkan-magic"))
        XCTAssertThrowsError(try manager.setSetting(bottle: "alpha", key: "sharedFolder", value: home.appendingPathComponent("missing").path))

        // Rename moves bottle directory and logs directory.
        let renamed = try await manager.rename(from: "alpha", to: "beta")
        XCTAssertEqual(renamed.name, "beta")
        XCTAssertEqual(try manager.load(named: "beta").env["TEST_KEY"], "42")
        XCTAssertEqual(try manager.list().map(\.name), ["beta", "gamma"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: try paths.bottleLogsDirectory(named: "beta").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottleLogsDirectory(named: "alpha").path))
        XCTAssertThrowsError(try manager.load(named: "alpha")) { error in
            XCTAssertEqual(error as? OpenWindowError, .bottleNotFound("alpha"))
        }

        // Rename collision fails cleanly.
        do {
            _ = try await manager.rename(from: "beta", to: "gamma")
            XCTFail("Expected bottleAlreadyExists")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .bottleAlreadyExists("gamma"))
        }

        // BottleFileLock non-blocking contention throws bottleLocked until unlocked.
        let lock1 = try manager.acquireLock(named: "beta", nonBlocking: true)
        XCTAssertThrowsError(try manager.acquireLock(named: "beta", nonBlocking: true)) { error in
            XCTAssertEqual(error as? OpenWindowError, .bottleLocked(name: "beta"))
        }
        lock1.unlock()
        let lock2 = try manager.acquireLock(named: "beta", nonBlocking: true)
        lock2.unlock()

        // Corrupted bottle.json throws bottleCorrupted.
        let gammaConfigURL = try paths.bottleConfigFile(named: "gamma")
        try Data("{not valid json".utf8).write(to: gammaConfigURL)
        XCTAssertThrowsError(try manager.load(named: "gamma")) { error in
            guard case .bottleCorrupted(name: "gamma", reason: _) = error as? OpenWindowError else {
                return XCTFail("Expected bottleCorrupted, got \(error)")
            }
        }

        // Delete removes both bottle dir and logs dir.
        try await manager.delete(named: "beta", runtime: okRuntime)
        try await manager.delete(named: "gamma", runtime: okRuntime)
        XCTAssertTrue(try manager.list().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottleLogsDirectory(named: "beta").path))
    }
}
