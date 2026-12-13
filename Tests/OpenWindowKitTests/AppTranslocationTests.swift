import Foundation
import XCTest
@testable import OpenWindowKit

final class AppTranslocationTests: XCTestCase {
    func testCheckDetectsTranslocatedPathsAndAllowsNormalBundlePaths() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)

        let translocatedURL = URL(
            fileURLWithPath: "/var/folders/xx/yy1234/T/AppTranslocation/12345678-1234-1234-1234-1234567890AB/d/Open Window.app",
            isDirectory: true
        )
        let translocatedStatus = AppTranslocation.check(bundleURL: translocatedURL)
        XCTAssertTrue(translocatedStatus.isTranslocated)
        XCTAssertEqual(translocatedStatus.bundlePath, translocatedURL.standardizedFileURL.path)
        XCTAssertEqual(translocatedStatus.detectionMethod, "path")
        XCTAssertEqual(translocatedStatus.userGuidance, AppTranslocation.guidanceMessage)

        let lowerTranslocatedURL = URL(
            fileURLWithPath: "/private/var/folders/aa/bb/T/apptranslocation/DEADBEEF/d/Open Window.app",
            isDirectory: true
        )
        XCTAssertTrue(AppTranslocation.check(bundleURL: lowerTranslocatedURL).isTranslocated)

        // Symlink pointing into an AppTranslocation directory must also be detected.
        let targetBundle = home.appendingPathComponent("AppTranslocation/UUID-1/d/Open Window.app", isDirectory: true)
        try FileManager.default.createDirectory(at: targetBundle, withIntermediateDirectories: true)
        let symlinkBundle = home.appendingPathComponent("Open Window.app", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkBundle, withDestinationURL: targetBundle)
        let symlinkStatus = AppTranslocation.check(bundleURL: symlinkBundle)
        XCTAssertTrue(symlinkStatus.isTranslocated)
        XCTAssertEqual(symlinkStatus.detectionMethod, "path")

        // Standard /Applications path is not translocated.
        let applicationsURL = URL(fileURLWithPath: "/Applications/Open Window.app", isDirectory: true)
        let normalStatus = AppTranslocation.check(bundleURL: applicationsURL)
        XCTAssertFalse(normalStatus.isTranslocated)
        XCTAssertEqual(normalStatus.bundlePath, "/Applications/Open Window.app")
        XCTAssertNil(normalStatus.detectionMethod)
        XCTAssertNil(normalStatus.userGuidance)

        // Existing non-translocated directory exercises Security framework SPI cleanly.
        let existingSafeBundle = home.appendingPathComponent("Safe/Open Window.app", isDirectory: true)
        try FileManager.default.createDirectory(at: existingSafeBundle, withIntermediateDirectories: true)
        let safeStatus = AppTranslocation.check(bundleURL: existingSafeBundle)
        XCTAssertFalse(safeStatus.isTranslocated)
        XCTAssertNil(safeStatus.detectionMethod)
        XCTAssertNil(safeStatus.userGuidance)

        XCTAssertNoThrow(try AppTranslocation.assertNotTranslocated(bundleURL: applicationsURL))
        XCTAssertThrowsError(try AppTranslocation.assertNotTranslocated(bundleURL: translocatedURL)) { error in
            XCTAssertEqual(
                error as? OpenWindowError,
                .appTranslocated(bundlePath: translocatedURL.standardizedFileURL.path)
            )
        }
    }

    func testBottleManagerCreateBlockedWhenTranslocatedCreatesZeroBottleFiles() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeScriptedMockRuntime(at: home.appendingPathComponent("rt"))
        let translocatedURL = URL(
            fileURLWithPath: "/var/folders/xx/yy/T/AppTranslocation/11111111-2222-3333-4444-555555555555/d/Open Window.app",
            isDirectory: true
        )

        let blockedBottleManager = BottleManager(paths: paths, bundleURL: translocatedURL)

        // 1. Bottles/ does not exist yet -> create throws and does not create Bottles/.
        do {
            _ = try await blockedBottleManager.create(name: "steam", runtime: runtime)
            XCTFail("Expected OpenWindowError.appTranslocated")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .appTranslocated(bundlePath: translocatedURL.standardizedFileURL.path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bottlesDirectory.path))

        // 2. Bottles/ pre-exists -> create throws and creates zero entries inside Bottles/.
        try paths.ensureDirectoryExists(paths.bottlesDirectory)
        do {
            _ = try await blockedBottleManager.create(name: "steam", runtime: runtime)
            XCTFail("Expected OpenWindowError.appTranslocated")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .appTranslocated(bundlePath: translocatedURL.standardizedFileURL.path))
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: paths.bottlesDirectory.path)
        XCTAssertTrue(entries.isEmpty, "Expected zero files in Bottles/, found \(entries)")

        // 3. Cleanup operations (delete) remain permitted even when translocated.
        let safeBottleManager = BottleManager(
            paths: paths,
            bundleURL: URL(fileURLWithPath: "/Applications/Open Window.app", isDirectory: true)
        )
        _ = try await safeBottleManager.create(name: "cleanup-ok", runtime: runtime)
        try await blockedBottleManager.delete(named: "cleanup-ok", runtime: runtime)
        XCTAssertTrue(try blockedBottleManager.list().isEmpty)
    }

    func testWineProcessManagerBlocksLaunchAndRunAndWaitWhenTranslocatedButAllowsKillAndReadLogs() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeScriptedMockRuntime(at: home.appendingPathComponent("rt"))
        let translocatedURL = URL(
            fileURLWithPath: "/var/folders/xx/yy/T/AppTranslocation/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/d/Open Window.app",
            isDirectory: true
        )

        let bottle = BottleConfig(name: "blocked")
        let bottleDir = try paths.bottleDirectory(named: "blocked")
        try paths.ensureDirectoryExists(bottleDir)

        let blockedProcessManager = WineProcessManager(paths: paths, bundleURL: translocatedURL)

        do {
            _ = try await blockedProcessManager.launch(
                bottle: bottle,
                runtime: runtime,
                executable: "steam.exe",
                environment: ["PATH": "/bin:/usr/bin"]
            )
            XCTFail("Expected launch to throw OpenWindowError.appTranslocated")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .appTranslocated(bundlePath: translocatedURL.standardizedFileURL.path))
        }

        do {
            _ = try await blockedProcessManager.runAndWait(
                bottle: bottle,
                runtime: runtime,
                executable: "steam.exe",
                environment: ["PATH": "/bin:/usr/bin"]
            )
            XCTFail("Expected runAndWait to throw OpenWindowError.appTranslocated")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .appTranslocated(bundlePath: translocatedURL.standardizedFileURL.path))
        }

        let logsDir = try paths.bottleLogsDirectory(named: "blocked")
        XCTAssertFalse(FileManager.default.fileExists(atPath: logsDir.path))

        // Cleanup operations (kill, readLogs, uninstall) are NOT blocked when translocated.
        try paths.ensureDirectoryExists(logsDir)
        let existingLog = try paths.bottleLogFile(named: "blocked", label: "wine")
        try Data("existing-log-line\n".utf8).write(to: existingLog)

        try await blockedProcessManager.kill(bottle: "blocked", runtime: runtime, timeout: .milliseconds(100))
        let readBack = try await blockedProcessManager.readLogs(bottle: "blocked", maxLines: 20)
        XCTAssertEqual(readBack, "existing-log-line")

        let cleanup = CleanupManager(paths: paths, processManager: blockedProcessManager)
        let after = try await cleanup.uninstall(all: true, runtime: runtime)
        XCTAssertEqual(after.totalBytes, 0)
    }
}
