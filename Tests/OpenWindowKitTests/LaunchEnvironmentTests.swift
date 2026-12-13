import Darwin
import Foundation
import XCTest
@testable import OpenWindowKit

final class LaunchEnvironmentTests: XCTestCase {
    /// Every launch creates the per-bottle DXMT/DXVK cache and DXVK log directories the environment names.
    func testLaunchCreatesCacheAndLogDirectoriesBeforeWineStarts() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        // The mock wine records whether each directory existed when it started.
        let runtime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("rt"),
            wineScriptBody: """
            #!/bin/sh
            for dir in "$DXMT_SHADER_CACHE_PATH" "$DXVK_STATE_CACHE_PATH" "$DXVK_LOG_PATH"; do
              if [ -d "$dir" ]; then echo "present $dir"; else echo "missing $dir"; fi
            done > "$WINEPREFIX/dirs.txt"
            exit 0
            """
        )
        let bottle = BottleConfig(name: "e2e")
        let bottleDir = try paths.bottleDirectory(named: "e2e")
        try paths.ensureDirectoryExists(bottleDir)
        let env = WineEnvironment.build(bottle: bottle, bottleDirectory: bottleDir, runtime: runtime, paths: paths)

        let expected = [
            try paths.bottleDXMTShaderCacheDirectory(named: "e2e"),
            try paths.bottleDXVKStateCacheDirectory(named: "e2e"),
            try paths.bottleDXVKLogsDirectory(named: "e2e")
        ]
        XCTAssertEqual(
            WineEnvironment.launchDirectoryVariables.map { env[$0] },
            expected.map(\.path)
        )
        for url in expected {
            XCTAssertTrue(url.path.hasPrefix("/"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }

        let manager = WineProcessManager(paths: paths)
        let result = try await manager.runAndWait(
            bottle: bottle, runtime: runtime, executable: "probe.exe", environment: env
        )
        XCTAssertEqual(result.terminationStatus, 0)

        let report = try String(contentsOf: bottleDir.appendingPathComponent("dirs.txt"), encoding: .utf8)
        XCTAssertEqual(report, expected.map { "present \($0.path)\n" }.joined())
    }

    /// `DXVK_LOG_PATH=none` and explicit paths outside the §3 footprint are never created.
    func testLaunchLeavesNonPathsAndOutsideFootprintOverridesAlone() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeScriptedMockRuntime(at: home.appendingPathComponent("rt"))
        let bottle = BottleConfig(name: "e2e")
        let bottleDir = try paths.bottleDirectory(named: "e2e")
        try paths.ensureDirectoryExists(bottleDir)
        let outside = home.appendingPathComponent("outside/dxvk", isDirectory: true)
        let env = WineEnvironment.build(
            bottle: bottle, bottleDirectory: bottleDir, runtime: runtime, paths: paths,
            overrides: WineEnvironmentOverrides(env: ["DXVK_LOG_PATH": "none", "DXVK_STATE_CACHE_PATH": outside.path])
        )

        let manager = WineProcessManager(paths: paths)
        _ = try await manager.runAndWait(bottle: bottle, runtime: runtime, executable: "probe.exe", environment: env)

        XCTAssertTrue(FileManager.default.fileExists(atPath: try paths.bottleDXMTShaderCacheDirectory(named: "e2e").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("none").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottleDXVKLogsDirectory(named: "e2e").path))
    }

    /// Deleting a bottle removes its merged compat database and shader caches; renaming carries them over.
    func testDeleteAndRenameHandlePerBottleCompatAndShaderCaches() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let runtime = try TestFixtures.makeScriptedMockRuntime(at: home.appendingPathComponent("rt"))
        let manager = BottleManager(paths: paths)
        let fm = FileManager.default
        for name in ["keep", "gone"] {
            _ = try await manager.create(name: name, runtime: runtime)
            try paths.ensureDirectoryExists(try paths.bottleDXMTShaderCacheDirectory(named: name))
            XCTAssertTrue(fm.fileExists(atPath: try paths.mergedCompatDBFile(bottle: name).path))
        }

        try await manager.delete(named: "gone", runtime: runtime)
        XCTAssertFalse(fm.fileExists(atPath: try paths.mergedCompatDBFile(bottle: "gone").path))
        XCTAssertFalse(fm.fileExists(atPath: try paths.bottleShaderCacheDirectory(named: "gone").path))
        XCTAssertTrue(fm.fileExists(atPath: try paths.mergedCompatDBFile(bottle: "keep").path))
        XCTAssertTrue(fm.fileExists(atPath: try paths.bottleShaderCacheDirectory(named: "keep").path))

        _ = try await manager.rename(from: "keep", to: "kept")
        XCTAssertFalse(fm.fileExists(atPath: try paths.mergedCompatDBFile(bottle: "keep").path))
        XCTAssertFalse(fm.fileExists(atPath: try paths.bottleShaderCacheDirectory(named: "keep").path))
        XCTAssertTrue(fm.fileExists(atPath: try paths.bottleDXMTShaderCacheDirectory(named: "kept").path))
    }

    /// Uninstall removes only Metal's cache for Open Window's loader, never the exe-keyed d3dm/dxmt caches
    /// that CrossOver can share, in both modes.
    func testUninstallRemovesOnlyTheWineLoaderMetalCache() async throws {
        for all in [false, true] {
            let home = try TestFixtures.makeTempHome(testCase: self)
            let darwinCache = home.appendingPathComponent("darwin-cache/C", isDirectory: true)
            let paths = OpenWindowPaths(homeDirectory: home, darwinUserCacheDirectory: darwinCache)
            let fm = FileManager.default

            let loaderCache = try XCTUnwrap(paths.wineLoaderMetalCacheDirectory)
            XCTAssertEqual(loaderCache.lastPathComponent, "dev.openwindow.OpenWindow.wineloader")
            let ours = loaderCache.appendingPathComponent("com.apple.metal/16777235_530/functions.data")
            let shared = [
                darwinCache.appendingPathComponent("d3dm/steam.exe/shaders.cache/version.bin"),
                darwinCache.appendingPathComponent("dxmt/steam.exe/com.apple.metal/functions.list"),
                darwinCache.appendingPathComponent("com.codeweavers.CrossOver.wineloader/com.apple.metal/x"),
            ]
            for file in [ours] + shared {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("cache".utf8).write(to: file)
            }

            let before = try CleanupManager(paths: paths).footprint()
            XCTAssertEqual(before.items.map(\.name), ["Application Support", "Caches", "Logs", "Metal Cache"])
            XCTAssertEqual(before.items.last?.sizeBytes, 5)

            let after = try await CleanupManager(paths: paths).uninstall(all: all)
            XCTAssertFalse(fm.fileExists(atPath: loaderCache.path), "all=\(all)")
            XCTAssertEqual(after.items.last?.exists, false)
            for file in shared {
                XCTAssertTrue(fm.fileExists(atPath: file.path), "all=\(all): \(file.path) must survive")
            }
        }
    }

    /// A symlink at the loader cache path is removed as a link; its target is untouched.
    func testUninstallNeverFollowsALoaderCacheSymlink() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let darwinCache = home.appendingPathComponent("darwin-cache/C", isDirectory: true)
        let paths = OpenWindowPaths(homeDirectory: home, darwinUserCacheDirectory: darwinCache)
        let fm = FileManager.default
        let decoy = home.appendingPathComponent("decoy/keep.txt")
        try fm.createDirectory(at: decoy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep-me".utf8).write(to: decoy)
        try fm.createDirectory(at: darwinCache, withIntermediateDirectories: true)
        let loaderCache = try XCTUnwrap(paths.wineLoaderMetalCacheDirectory)
        try fm.createSymbolicLink(at: loaderCache, withDestinationURL: decoy.deletingLastPathComponent())

        _ = try await CleanupManager(paths: paths).uninstall(all: true)

        var st = stat()
        XCTAssertNotEqual(lstat(loaderCache.path, &st), 0)
        XCTAssertEqual(try String(contentsOf: decoy, encoding: .utf8), "keep-me")
    }

    /// Isolated homes (tests, footprint-check.sh) never get the real DARWIN_USER_CACHE_DIR.
    func testOnlyTheRealHomeGetsTheDarwinUserCacheDirectory() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        XCTAssertNil(OpenWindowPaths(homeDirectory: home).darwinUserCacheDirectory)
        XCTAssertNil(OpenWindowPaths.forHome(home).darwinUserCacheDirectory)
        XCTAssertNil(OpenWindowPaths.forHome(home).wineLoaderMetalCacheDirectory)

        let system = try XCTUnwrap(OpenWindowPaths.systemDarwinUserCacheDirectory())
        let live = OpenWindowPaths.forHome(try XCTUnwrap(OpenWindowPaths.accountHomeDirectory()))
        XCTAssertEqual(live.darwinUserCacheDirectory?.path, system.standardizedFileURL.path)
        XCTAssertEqual(
            live.wineLoaderMetalCacheDirectory?.path,
            system.appendingPathComponent("dev.openwindow.OpenWindow.wineloader").standardizedFileURL.path
        )
    }
}
