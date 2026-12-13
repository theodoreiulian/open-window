import Foundation
import XCTest
@testable import OpenWindowKit

final class PathsTests: XCTestCase {
    func testAllErrorsHaveDescriptions() {
        let errors: [OpenWindowError] = [
            .pathOutsideFootprint(path: "/etc/passwd", allowedRoots: ["/tmp/a"]),
            .invalidBottleName(".."),
            .bottleAlreadyExists("steam"),
            .bottleNotFound("missing"),
            .bottleLocked(name: "steam"),
            .bottleCorrupted(name: "steam", reason: "bad json"),
            .runtimeNotFound(searchedPaths: ["/a"]),
            .runtimeInvalid(path: "/b", reason: "missing"),
            .rosettaNotInstalled,
            .d3dmetalInvalid(path: "/c", reason: "empty"),
            .processLaunchFailed(executable: "wine", reason: "enoent"),
            .processExitedWithError(executable: "wineboot", exitCode: 1, stderrSnippet: "boom"),
            .downloadFailed(url: "https://example.com", reason: "timeout"),
            .insecureURL("http://example.com"),
            .installerVerificationFailed(reason: "not signed"),
            .steamNotInstalled(bottle: "steam"),
            .vdfParseError(line: 3, message: "unexpected brace"),
            .compatDBInvalid(path: "/compat.json", reason: "bad"),
            .ioError(operation: "read", path: "/x", underlying: "perm"),
            .invalidSettingKey("foo"),
            .invalidSettingValue(key: "msync", value: "maybe", expected: "bool"),
            .appTranslocated(bundlePath: "/var/folders/xx/yy/T/AppTranslocation/12345678-1234-1234-1234-1234567890AB/d/Open Window.app"),
            .cancelled
        ]
        for err in errors {
            XCTAssertFalse((err.errorDescription ?? "").isEmpty)
        }
        let translocatedDesc = OpenWindowError.appTranslocated(bundlePath: "/tmp/AppTranslocation/abc/d/Open Window.app").errorDescription ?? ""
        XCTAssertTrue(translocatedDesc.contains("/tmp/AppTranslocation/abc/d/Open Window.app"))
        XCTAssertTrue(translocatedDesc.contains("/Applications"))
    }

    func testExactSection3FootprintLocations() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)

        XCTAssertEqual(
            paths.applicationSupportRoot,
            home.appendingPathComponent("Library/Application Support/OpenWindow", isDirectory: true)
        )
        XCTAssertEqual(
            paths.cachesRoot,
            home.appendingPathComponent("Library/Caches/OpenWindow", isDirectory: true)
        )
        XCTAssertEqual(
            paths.logsRoot,
            home.appendingPathComponent("Library/Logs/OpenWindow", isDirectory: true)
        )
        XCTAssertEqual(
            paths.allFootprintRoots,
            [paths.applicationSupportRoot, paths.cachesRoot, paths.logsRoot]
        )

        // Subpaths map cleanly inside their respective §3 roots.
        XCTAssertTrue(paths.isContained(try paths.bottleDirectory(named: "steam"), within: paths.applicationSupportRoot))
        XCTAssertTrue(paths.isContained(try paths.bottleConfigFile(named: "steam"), within: paths.applicationSupportRoot))
        XCTAssertTrue(paths.isContained(try paths.bottleLockFile(named: "steam"), within: paths.applicationSupportRoot))
        XCTAssertTrue(paths.isContained(try paths.bottleDriveC(named: "steam"), within: paths.applicationSupportRoot))
        XCTAssertTrue(paths.isContained(try paths.bottleDosDevices(named: "steam"), within: paths.applicationSupportRoot))
        let userTemp = try paths.bottleUserTempDirectory(named: "steam", user: "tester")
        XCTAssertEqual(
            userTemp,
            try paths.bottleDriveC(named: "steam").appendingPathComponent("users/tester/Temp", isDirectory: true)
        )
        XCTAssertTrue(paths.isContained(userTemp, within: try paths.bottleDirectory(named: "steam")))
        let fallbackTemp = try paths.bottleUserTempDirectory(named: "steam", user: "../evil")
        XCTAssertEqual(
            fallbackTemp,
            try paths.bottleDriveC(named: "steam").appendingPathComponent("users/user/Temp", isDirectory: true)
        )
        XCTAssertTrue(paths.isContained(fallbackTemp, within: try paths.bottleDirectory(named: "steam")))
        XCTAssertThrowsError(try paths.bottleUserTempDirectory(named: "../bad", user: "user")) { error in
            XCTAssertEqual(error as? OpenWindowError, .invalidBottleName("../bad"))
        }
        XCTAssertTrue(paths.isContained(try paths.d3dmetalVersionDirectory(version: "3.0"), within: paths.applicationSupportRoot))
        XCTAssertTrue(paths.isContained(paths.userCompatDBFile, within: paths.applicationSupportRoot))
        XCTAssertEqual(
            try paths.mergedCompatDBFile(bottle: "steam"),
            paths.compatDirectory.appendingPathComponent("merged/steam.json", isDirectory: false)
        )
        XCTAssertNotEqual(try paths.mergedCompatDBFile(bottle: "steam"), try paths.mergedCompatDBFile(bottle: "e2e"))
        XCTAssertThrowsError(try paths.mergedCompatDBFile(bottle: "../x"))
        XCTAssertTrue(paths.isContained(paths.settingsFile, within: paths.applicationSupportRoot))

        XCTAssertTrue(paths.isContained(paths.steamInstallerFile, within: paths.cachesRoot))
        XCTAssertTrue(paths.isContained(paths.vcRedistX86File, within: paths.downloadsDirectory))
        XCTAssertEqual(paths.vcRedistX86File.lastPathComponent, "vc_redist.x86.exe")
        XCTAssertTrue(paths.isContained(paths.vcRedistX64File, within: paths.downloadsDirectory))
        XCTAssertEqual(paths.vcRedistX64File.lastPathComponent, "vc_redist.x64.exe")
        XCTAssertEqual(
            try paths.bottleDXMTShaderCacheDirectory(named: "steam"),
            paths.cachesRoot.appendingPathComponent("shaders/steam/dxmt", isDirectory: true)
        )
        XCTAssertEqual(
            try paths.bottleDXVKStateCacheDirectory(named: "steam"),
            paths.cachesRoot.appendingPathComponent("shaders/steam/dxvk", isDirectory: true)
        )
        XCTAssertEqual(
            try paths.bottleDXVKLogsDirectory(named: "steam"),
            paths.logsRoot.appendingPathComponent("steam/dxvk", isDirectory: true)
        )
        XCTAssertThrowsError(try paths.bottleDXMTShaderCacheDirectory(named: "../x"))
        XCTAssertTrue(paths.isContained(try paths.headerImageFile(appID: 570), within: paths.cachesRoot))

        XCTAssertTrue(paths.isContained(try paths.bottleLogFile(named: "steam", label: "wine"), within: paths.logsRoot))
        XCTAssertTrue(paths.isContained(try paths.bottlePIDsFile(named: "steam"), within: paths.logsRoot))

        XCTAssertThrowsError(try paths.headerImageFile(appID: 0))
        XCTAssertThrowsError(try paths.headerImageFile(appID: -42))
    }

    func testValidateComponentNameRejectsUnsafeInputs() throws {
        let invalidNames = [
            "",
            "   ",
            ".",
            "..",
            ".hidden",
            ".DS_Store",
            "a/b",
            "a\\b",
            "C:drive",
            "bad\0name",
            "bad\nname",
            "bad\rname",
            "bad\tname",
            "bad\u{001B}name",
            "bad\u{007F}name",
            String(repeating: "a", count: 129)
        ]

        for invalid in invalidNames {
            XCTAssertThrowsError(try OpenWindowPaths.validateComponentName(invalid), "Expected rejection for '\(invalid.debugDescription)'") { error in
                XCTAssertEqual(error as? OpenWindowError, .invalidBottleName(invalid))
            }
        }

        let maxLen = String(repeating: "b", count: 128)
        XCTAssertEqual(try OpenWindowPaths.validateComponentName(maxLen), maxLen)
        XCTAssertEqual(try OpenWindowPaths.validateComponentName("steam-main_01"), "steam-main_01")
    }

    func testContainmentMacOSSymlinkedVarAndPrefixAndTraversalAndSymlinkEscapes() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        try paths.ensureDirectoryExists(paths.bottlesDirectory)

        // macOS /var vs /private/var equivalence when one side uses /var and the other uses /private/var.
        if home.path.hasPrefix("/var/") || home.path.hasPrefix("/private/var/") {
            let unprefixedHomePath = home.path.hasPrefix("/private/var/")
                ? String(home.path.dropFirst("/private".count))
                : home.path
            let varHome = URL(fileURLWithPath: unprefixedHomePath, isDirectory: true)
            let varPaths = OpenWindowPaths(homeDirectory: varHome)
            let bottleViaPrivate = try paths.bottleDirectory(named: "steam")
            let bottleViaVar = try varPaths.bottleDirectory(named: "steam")

            XCTAssertTrue(varPaths.isContained(bottleViaPrivate, within: varPaths.applicationSupportRoot))
            XCTAssertTrue(paths.isContained(bottleViaVar, within: paths.applicationSupportRoot))
            XCTAssertNoThrow(try varPaths.assertContainedInFootprint(bottleViaPrivate))
            XCTAssertNoThrow(try paths.assertContainedInFootprint(bottleViaVar))
        }

        // Sibling prefix traps (e.g. OpenWindowEvil, OpenWindow2).
        let evilSibling = home.appendingPathComponent("Library/Application Support/OpenWindowEvil/Bottles/x")
        let numericSibling = home.appendingPathComponent("Library/Application Support/OpenWindow2/Bottles/x")
        let cacheEvilSibling = home.appendingPathComponent("Library/Caches/OpenWindowEvil/headers/1.jpg")
        XCTAssertFalse(paths.isContained(evilSibling, within: paths.applicationSupportRoot))
        XCTAssertFalse(paths.isContained(numericSibling, within: paths.applicationSupportRoot))
        XCTAssertFalse(paths.isContained(cacheEvilSibling, within: paths.cachesRoot))
        XCTAssertThrowsError(try paths.assertContainedInFootprint(evilSibling)) { error in
            guard case .pathOutsideFootprint = error as? OpenWindowError else {
                return XCTFail("Expected pathOutsideFootprint, got \(error)")
            }
        }

        // `..` traversal escaping the footprint.
        let dotDotEscape = paths.bottlesDirectory.appendingPathComponent("../../../../Outside")
        XCTAssertFalse(paths.isContained(dotDotEscape, within: paths.applicationSupportRoot))
        XCTAssertThrowsError(try paths.assertContainedInFootprint(dotDotEscape))

        // Symlink escape pointing outside footprint (both directory target and broken symlink target).
        let outsideTarget = home.appendingPathComponent("OutsideSecret", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideTarget, withIntermediateDirectories: true)

        let symlinkEscape = paths.bottlesDirectory.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideTarget)
        XCTAssertFalse(paths.isContained(symlinkEscape, within: paths.bottlesDirectory))
        XCTAssertFalse(paths.isContained(symlinkEscape.appendingPathComponent("file.txt"), within: paths.bottlesDirectory))
        XCTAssertFalse(paths.isContained(symlinkEscape.appendingPathComponent("../OutsideSecret"), within: paths.bottlesDirectory))
        XCTAssertThrowsError(try paths.assertContainedInFootprint(symlinkEscape.appendingPathComponent("nested")))

        let relativeEscape = paths.bottlesDirectory.appendingPathComponent("rel-escape")
        try FileManager.default.createSymbolicLink(atPath: relativeEscape.path, withDestinationPath: "../../../OutsideSecret")
        XCTAssertFalse(paths.isContained(relativeEscape, within: paths.applicationSupportRoot))

        let brokenEscape = paths.bottlesDirectory.appendingPathComponent("broken-escape")
        try FileManager.default.createSymbolicLink(atPath: brokenEscape.path, withDestinationPath: "/etc/nonexistent_openwindow_target")
        XCTAssertFalse(paths.isContained(brokenEscape, within: paths.bottlesDirectory))
        XCTAssertThrowsError(try paths.assertContainedInFootprint(brokenEscape))

        // Symlink remaining inside the footprint is still contained.
        let internalTarget = try paths.bottleDirectory(named: "real-target")
        try paths.ensureDirectoryExists(internalTarget)
        let internalLink = paths.bottlesDirectory.appendingPathComponent("internal-link")
        try FileManager.default.createSymbolicLink(at: internalLink, withDestinationURL: internalTarget)
        XCTAssertTrue(paths.isContained(internalLink, within: paths.bottlesDirectory))
        XCTAssertNoThrow(try paths.assertContainedInFootprint(internalLink))
    }

    func testEnsureDirectoryExistsRejectsOutsideURLs() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)

        let outsideDir = home.appendingPathComponent("OutsideDir", isDirectory: true)
        XCTAssertThrowsError(try paths.ensureDirectoryExists(outsideDir)) { error in
            guard case .pathOutsideFootprint = error as? OpenWindowError else {
                return XCTFail("Expected pathOutsideFootprint, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideDir.path))

        let siblingTrap = home.appendingPathComponent("Library/Application Support/OpenWindowEvil/sub", isDirectory: true)
        XCTAssertThrowsError(try paths.ensureDirectoryExists(siblingTrap)) { error in
            guard case .pathOutsideFootprint = error as? OpenWindowError else {
                return XCTFail("Expected pathOutsideFootprint, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: siblingTrap.path))

        // Symlink inside footprint pointing outside must also be rejected without creating outside directories.
        try paths.ensureDirectoryExists(paths.bottlesDirectory)
        let outsideTarget = home.appendingPathComponent("EscapeTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideTarget, withIntermediateDirectories: true)
        let symlinkEscape = paths.bottlesDirectory.appendingPathComponent("evil-link")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideTarget)

        let nestedThroughEscape = symlinkEscape.appendingPathComponent("should-not-exist", isDirectory: true)
        XCTAssertThrowsError(try paths.ensureDirectoryExists(nestedThroughEscape)) { error in
            guard case .pathOutsideFootprint = error as? OpenWindowError else {
                return XCTFail("Expected pathOutsideFootprint, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideTarget.appendingPathComponent("should-not-exist").path))
    }
}
