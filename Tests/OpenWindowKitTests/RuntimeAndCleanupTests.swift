import Foundation
import XCTest
@testable import OpenWindowKit

final class RuntimeAndCleanupTests: XCTestCase {
    func testWineRuntimeLocateSearchOrder() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let envRuntimeDir = home.appendingPathComponent("env-runtime", isDirectory: true)
        let bundleResourcesDir = home.appendingPathComponent("App.app/Contents/Resources", isDirectory: true)
        let bundleRuntimeDir = bundleResourcesDir.appendingPathComponent("runtime", isDirectory: true)
        let exeDir = home.appendingPathComponent("AltApp.app/Contents/MacOS", isDirectory: true)
        let exeURL = exeDir.appendingPathComponent("OpenWindowApp", isDirectory: false)
        let exeDerivedRuntimeDir = home.appendingPathComponent("AltApp.app/Contents/Resources/runtime", isDirectory: true)

        _ = try TestFixtures.makeSyntheticRuntime(at: envRuntimeDir)
        _ = try TestFixtures.makeSyntheticRuntime(at: bundleRuntimeDir)
        _ = try TestFixtures.makeSyntheticRuntime(at: exeDerivedRuntimeDir)
        try FileManager.default.createDirectory(at: exeDir, withIntermediateDirectories: true)

        // 1. OW_RUNTIME wins over bundleResourceURL and executableURL.
        let viaEnv = try WineRuntime.locate(
            environment: ["OW_RUNTIME": envRuntimeDir.path],
            bundleResourceURL: bundleResourcesDir,
            executableURL: exeURL,
            verifyArchitecture: true
        )
        XCTAssertEqual(viaEnv.source, .environmentOverride)
        XCTAssertEqual(viaEnv.rootURL.standardizedFileURL.path, envRuntimeDir.standardizedFileURL.path)

        // Invalid OW_RUNTIME fails fast instead of silently falling back.
        let missingEnvPath = home.appendingPathComponent("missing-env-rt").path
        XCTAssertThrowsError(
            try WineRuntime.locate(
                environment: ["OW_RUNTIME": missingEnvPath],
                bundleResourceURL: bundleResourcesDir,
                executableURL: exeURL
            )
        ) { error in
            XCTAssertEqual(error as? OpenWindowError, .runtimeNotFound(searchedPaths: [URL(fileURLWithPath: missingEnvPath).standardizedFileURL.path]))
        }

        // 2. bundleResourceURL/runtime wins over executableURL/../../Resources/runtime.
        let viaBundle = try WineRuntime.locate(
            environment: [:],
            bundleResourceURL: bundleResourcesDir,
            executableURL: exeURL,
            verifyArchitecture: true
        )
        XCTAssertEqual(viaBundle.source, .appBundle)
        XCTAssertEqual(viaBundle.rootURL.standardizedFileURL.path, bundleRuntimeDir.standardizedFileURL.path)

        // 3. executableURL/../../Resources/runtime used when bundleResourceURL is missing/absent.
        let missingBundleResources = home.appendingPathComponent("NoBundleResources", isDirectory: true)
        let viaExecutable = try WineRuntime.locate(
            environment: [:],
            bundleResourceURL: missingBundleResources,
            executableURL: exeURL,
            verifyArchitecture: true
        )
        XCTAssertEqual(viaExecutable.source, .appBundle)
        XCTAssertEqual(viaExecutable.rootURL.standardizedFileURL.path, exeDerivedRuntimeDir.standardizedFileURL.path)

        // 4. Missing everywhere throws runtimeNotFound with searched paths.
        let emptyExe = home.appendingPathComponent("EmptyApp.app/Contents/MacOS/ow", isDirectory: false)
        XCTAssertThrowsError(
            try WineRuntime.locate(
                environment: [:],
                bundleResourceURL: missingBundleResources,
                executableURL: emptyExe
            )
        ) { error in
            guard case let .runtimeNotFound(searchedPaths) = error as? OpenWindowError else {
                return XCTFail("Expected runtimeNotFound, got \(error)")
            }
            XCTAssertEqual(searchedPaths.count, 2)
        }
    }

    func testRuntimeManifestDecodesArrayAndObjectComponents() throws {
        let arrayJSON = """
        {
          "schemaVersion": 1,
          "version": "1.2.3",
          "builtAt": "2026-12-08T00:00:00Z",
          "arch": "x86_64",
          "components": [
            { "name": "wine", "version": "10.0", "sha256": "abc", "license": "LGPL-2.1" },
            { "name": "dxmt", "version": "0.30", "license": "MIT" }
          ]
        }
        """
        let fromArray = try JSONDecoder().decode(RuntimeManifest.self, from: Data(arrayJSON.utf8))
        XCTAssertEqual(fromArray.version, "1.2.3")
        XCTAssertEqual(fromArray.components.count, 2)
        XCTAssertEqual(fromArray.components.map(\.name), ["wine", "dxmt"])
        XCTAssertEqual(fromArray.components[0].sha256, "abc")

        let objectJSON = """
        {
          "schemaVersion": 1,
          "version": "1.2.3",
          "components": {
            "dxvk": { "version": "2.4", "license": "zlib" },
            "wine": { "name": "crossover-wine", "version": "26.3", "sourceURL": "https://example.com" }
          }
        }
        """
        let fromObject = try JSONDecoder().decode(RuntimeManifest.self, from: Data(objectJSON.utf8))
        XCTAssertEqual(fromObject.components.count, 2)
        XCTAssertEqual(fromObject.components[0].name, "dxvk")
        XCTAssertEqual(fromObject.components[0].version, "2.4")
        XCTAssertEqual(fromObject.components[1].name, "crossover-wine")
        XCTAssertEqual(fromObject.components[1].version, "26.3")

        let stringDictJSON = """
        {
          "version": "1.2.3",
          "components": { "moltenvk": "1.2.10" }
        }
        """
        let fromStringDict = try JSONDecoder().decode(RuntimeManifest.self, from: Data(stringDictJSON.utf8))
        XCTAssertEqual(fromStringDict.components, [RuntimeComponent(name: "moltenvk", version: "1.2.10")])
    }

    func testMachOInspectorThinFatARM64AndCorruptRejection() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let thinX64 = home.appendingPathComponent("thin-x64")
        let fatWithX64 = home.appendingPathComponent("fat-arm64-x64")
        let fatArmOnly = home.appendingPathComponent("fat-arm64-only")
        let thinArm64 = home.appendingPathComponent("thin-arm64")
        let thin32 = home.appendingPathComponent("thin-32")
        let corrupt = home.appendingPathComponent("corrupt")
        let tiny = home.appendingPathComponent("tiny")
        let dir = home.appendingPathComponent("a-dir", isDirectory: true)

        try TestFixtures.makeSyntheticX86_64MachO(at: thinX64)
        try TestFixtures.makeSyntheticFatMachO(
            at: fatWithX64,
            architectures: [MachOInspector.cpuTypeARM64, MachOInspector.cpuTypeX86_64]
        )
        try TestFixtures.makeSyntheticFatMachO(
            at: fatArmOnly,
            architectures: [MachOInspector.cpuTypeARM64]
        )
        try TestFixtures.makeSyntheticARM64MachO(at: thinArm64)
        try TestFixtures.makeSynthetic32BitMachO(at: thin32)
        try Data("#!/bin/sh\necho hi\n".utf8).write(to: corrupt)
        try Data([0xCF, 0xFA, 0xED]).write(to: tiny)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        XCTAssertNoThrow(try MachOInspector.verifyX86_64MachO(at: thinX64))
        XCTAssertNoThrow(try MachOInspector.verifyX86_64MachO(at: fatWithX64))

        for invalidURL in [thinArm64, fatArmOnly, thin32, corrupt, tiny, dir] {
            XCTAssertThrowsError(try MachOInspector.verifyX86_64MachO(at: invalidURL), "Expected rejection for \(invalidURL.lastPathComponent)") { error in
                guard case .runtimeInvalid = error as? OpenWindowError else {
                    return XCTFail("Expected runtimeInvalid, got \(error)")
                }
            }
        }
    }

    func testD3DMetalManagerLayoutsDiscoveryAndLatest() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let d3dMgr = D3DMetalManager(paths: paths)

        XCTAssertTrue(try d3dMgr.discoverAll().isEmpty)
        XCTAssertNil(try d3dMgr.latest())

        // Layout 1: direct {external,wine}
        let directSrc = home.appendingPathComponent("src-direct", isDirectory: true)
        try TestFixtures.makeD3DMetalTree(at: directSrc, layoutSubdir: "", plistVersion: "2.0")
        let direct = try d3dMgr.importComponent(from: directSrc)
        XCTAssertEqual(direct.version, "2.0")
        XCTAssertTrue(paths.isContained(direct.rootURL, within: paths.d3dmetalDirectory))
        XCTAssertNotNil(direct.d3dSharedLibraryURL)

        // Layout 2: lib/{external,wine}
        let libSrc = home.appendingPathComponent("src-lib", isDirectory: true)
        try TestFixtures.makeD3DMetalTree(at: libSrc, layoutSubdir: "lib")
        let v3 = try d3dMgr.importComponent(from: libSrc, version: "3.0")
        XCTAssertEqual(v3.version, "3.0")

        // Layout 3: redist/lib/{external,wine}
        let redistSrc = home.appendingPathComponent("src-redist", isDirectory: true)
        try TestFixtures.makeD3DMetalTree(at: redistSrc, layoutSubdir: "redist/lib")
        let v3_10 = try d3dMgr.importComponent(from: redistSrc, version: "3.10")
        XCTAssertEqual(v3_10.version, "3.10")

        let all = try d3dMgr.discoverAll()
        XCTAssertEqual(all.map(\.version), ["3.10", "3.0", "2.0"])
        XCTAssertEqual(try d3dMgr.latest()?.version, "3.10")

        // Invalid layouts rejected.
        let missingWineDLLs = home.appendingPathComponent("src-no-dlls", isDirectory: true)
        try TestFixtures.makeD3DMetalTree(at: missingWineDLLs, includeWineDLL: false)
        XCTAssertThrowsError(try d3dMgr.importComponent(from: missingWineDLLs, version: "1.0")) { error in
            guard case .d3dmetalInvalid = error as? OpenWindowError else {
                return XCTFail("Expected d3dmetalInvalid, got \(error)")
            }
        }

        let missingSharedLib = home.appendingPathComponent("src-no-dylib", isDirectory: true)
        try TestFixtures.makeD3DMetalTree(at: missingSharedLib, includeSharedLib: false)
        XCTAssertThrowsError(try d3dMgr.importComponent(from: missingSharedLib, version: "1.0")) { error in
            guard case .d3dmetalInvalid = error as? OpenWindowError else {
                return XCTFail("Expected d3dmetalInvalid, got \(error)")
            }
        }
    }

    func testCleanupManagerFootprintAndUninstallStrictlyConfinedToSection3Roots() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let cleanup = CleanupManager(paths: paths)
        let fm = FileManager.default

        // Create decoy sibling files outside the §3 roots inside the isolated temp HOME.
        let decoyDocs = home.appendingPathComponent("Documents/user-data.txt")
        let decoyAppSupport = home.appendingPathComponent("Library/Application Support/OpenWindowEvil/keep.txt")
        let decoyCaches = home.appendingPathComponent("Library/Caches/OtherApp/keep.txt")
        let decoyLogs = home.appendingPathComponent("Library/Logs/OtherApp/keep.txt")
        for decoy in [decoyDocs, decoyAppSupport, decoyCaches, decoyLogs] {
            try fm.createDirectory(at: decoy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("keep-me".utf8).write(to: decoy)
        }

        // Populate all three §3 roots.
        try paths.ensureDirectoryExists(paths.bottlesDirectory)
        try Data(repeating: 0x41, count: 100).write(to: paths.settingsFile)
        try paths.ensureDirectoryExists(paths.downloadsDirectory)
        try Data(repeating: 0x42, count: 250).write(to: paths.steamInstallerFile)
        let logFile = try paths.bottleLogFile(named: "steam", label: "wine")
        try paths.ensureDirectoryExists(logFile.deletingLastPathComponent())
        try Data(repeating: 0x43, count: 50).write(to: logFile)

        let before = try cleanup.footprint()
        XCTAssertEqual(before.totalBytes, 400)
        XCTAssertEqual(before.items.count, 3)
        XCTAssertTrue(before.items.allSatisfy(\.exists))

        // Partial uninstall (all: false) removes Caches and Logs only.
        let partial = try await cleanup.uninstall(all: false)
        XCTAssertEqual(partial.totalBytes, 100)
        XCTAssertTrue(fm.fileExists(atPath: paths.applicationSupportRoot.path))
        XCTAssertFalse(fm.fileExists(atPath: paths.cachesRoot.path))
        XCTAssertFalse(fm.fileExists(atPath: paths.logsRoot.path))

        // Full uninstall (all: true) stops running bottle processes and removes all 3 §3 roots.
        let pidMarker = home.appendingPathComponent("active_mock.pid")
        let sleepRuntime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("sleep-rt"),
            wineScriptBody: """
            #!/bin/sh
            printf '%s\\n' "$$" > "\(pidMarker.path)"
            exec /bin/sleep "$@"
            """,
            wineserverScriptBody: """
            #!/bin/sh
            if [ "$1" = "-k" ] && [ -f "\(pidMarker.path)" ]; then
              kill -TERM "$(cat "\(pidMarker.path)")" 2>/dev/null || true
            fi
            exit 0
            """
        )
        let processMgr = WineProcessManager(paths: paths)
        let runningBottleDir = try paths.bottleDirectory(named: "active")
        try paths.ensureDirectoryExists(runningBottleDir)
        let tracked = try await processMgr.launch(
            bottle: BottleConfig(name: "active"),
            runtime: sleepRuntime,
            executable: "30",
            environment: ["PATH": "/bin:/usr/bin"]
        )
        XCTAssertGreaterThan(tracked.pid, 0)
        let runningBefore = await processMgr.isRunning(bottle: "active")
        XCTAssertTrue(runningBefore)

        let fullCleanup = CleanupManager(paths: paths, processManager: processMgr)
        let after = try await fullCleanup.uninstall(all: true, runtime: sleepRuntime)
        XCTAssertEqual(after.totalBytes, 0)
        XCTAssertTrue(after.items.allSatisfy { !$0.exists && $0.sizeBytes == 0 })
        let runningAfter = await processMgr.isRunning(bottle: "active")
        XCTAssertFalse(runningAfter)

        // All outside decoys remain completely untouched.
        for decoy in [decoyDocs, decoyAppSupport, decoyCaches, decoyLogs] {
            XCTAssertTrue(fm.fileExists(atPath: decoy.path), "Decoy file unexpectedly deleted: \(decoy.path)")
            XCTAssertEqual(try String(contentsOf: decoy, encoding: .utf8), "keep-me")
        }
    }
}
