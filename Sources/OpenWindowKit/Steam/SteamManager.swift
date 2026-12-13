import Foundation
import os

/// Metadata for a Steam game discovered inside a Wine bottle.
public struct SteamGame: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { appID }
    public let appID: Int
    public let name: String
    public let installDir: String
    public let sizeOnDisk: UInt64
    public let libraryPath: String
    public let hostInstallURL: URL?
    public let stateFlags: Int?

    public init(
        appID: Int,
        name: String,
        installDir: String,
        sizeOnDisk: UInt64,
        libraryPath: String,
        hostInstallURL: URL?,
        stateFlags: Int?
    ) {
        self.appID = appID
        self.name = name
        self.installDir = installDir
        self.sizeOnDisk = sizeOnDisk
        self.libraryPath = libraryPath
        self.hostInstallURL = hostInstallURL
        self.stateFlags = stateFlags
    }
}

/// Progress update emitted while installing Windows Steam into a bottle.
public struct SteamInstallProgress: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        case downloading
        case verifying
        case installing
        case finished
    }

    public let phase: Phase
    public let fractionCompleted: Double?
    public let message: String

    public init(phase: Phase, fractionCompleted: Double?, message: String) {
        self.phase = phase
        self.fractionCompleted = fractionCompleted
        self.message = message
    }
}

/// Launch options for starting Steam or a Steam game.
public struct SteamLaunchConfiguration: Codable, Sendable, Equatable {
    public var extraArguments: [String]

    public init(extraArguments: [String] = []) {
        self.extraArguments = extraArguments
    }
}

/// Mechanism used when launching a Steam game via `steam.exe`.
public enum SteamGameLaunchMode: String, Codable, Sendable {
    case applaunch
    case uri
}

/// Download URLs for Windows Steam installation prerequisites.
public struct SteamPrerequisiteURLs: Sendable, Equatable {
    public var vcRedistX86: URL
    public var vcRedistX64: URL

    public init(
        vcRedistX86: URL = SteamManager.vcRedistX86URL,
        vcRedistX64: URL = SteamManager.vcRedistX64URL
    ) {
        self.vcRedistX86 = vcRedistX86
        self.vcRedistX64 = vcRedistX64
    }

    public static let `default` = SteamPrerequisiteURLs()
}

/// Manages Windows Steam installation, library discovery, and launching inside bottles.
public struct SteamManager: Sendable {
    public static let defaultInstallerURL: URL = {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "cdn.fastly.steamstatic.com"
        components.path = "/client/installer/SteamSetup.exe"
        guard let url = components.url else {
            preconditionFailure("Unable to construct default Steam installer URL")
        }
        return url
    }()

    public static let vcRedistX86URL = URL(string: "https://aka.ms/vs/17/release/vc_redist.x86.exe")!
    public static let vcRedistX64URL = URL(string: "https://aka.ms/vs/17/release/vc_redist.x64.exe")!

    private static let logger = Logger(subsystem: "dev.openwindow.OpenWindowKit", category: "Steam")

    private let paths: OpenWindowPaths
    private let bottleManager: BottleManager
    private let processManager: WineProcessManager
    private let compatDB: CompatDB?
    private let session: URLSession

    public init(
        paths: OpenWindowPaths = .live,
        bottleManager: BottleManager? = nil,
        processManager: WineProcessManager? = nil,
        compatDB: CompatDB? = nil,
        session: URLSession = OpenWindowNetwork.session
    ) {
        self.paths = paths
        let resolvedProcessManager = processManager ?? WineProcessManager(paths: paths)
        self.processManager = resolvedProcessManager
        self.bottleManager = bottleManager ?? BottleManager(paths: paths, processManager: resolvedProcessManager)
        self.compatDB = compatDB
        self.session = session
    }

    /// Returns the host URL to `steam.exe` inside bottle `name`, or `nil` if Steam is not installed.
    public func steamExecutableURL(inBottle name: String) throws -> URL? {
        let bottleDir = try paths.bottleDirectory(named: name)
        try assertDirectoryExists(bottleDir, bottleName: name)

        let driveC = try paths.bottleDriveC(named: name)
        try paths.assertContained(driveC, within: bottleDir)

        let candidates = [
            driveC.appendingPathComponent("Program Files (x86)/Steam/steam.exe", isDirectory: false),
            driveC.appendingPathComponent("Program Files/Steam/steam.exe", isDirectory: false),
        ]

        for candidate in candidates {
            try paths.assertContained(candidate, within: driveC)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
               !isDirectory.boolValue
            {
                return candidate
            }
        }

        return nil
    }

    /// Returns `true` when `steam.exe` is present inside bottle `name`.
    public func isSteamInstalled(inBottle name: String) throws -> Bool {
        try steamExecutableURL(inBottle: name) != nil
    }

    /// Downloads, verifies, and silently installs Windows Steam (`SteamSetup.exe /S`) into bottle `name`.
    @discardableResult
    public func install(
        inBottle name: String,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent? = nil,
        installerURL: URL = Self.defaultInstallerURL,
        minimumInstallerSize: UInt64 = 512 * 1024,
        progress: (@Sendable (SteamInstallProgress) -> Void)? = nil,
        installPrerequisites: Bool = true,
        prerequisiteURLs: SteamPrerequisiteURLs = .default
    ) async throws -> PEVerificationResult {
        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        guard installerURL.scheme?.lowercased() == "https" else {
            throw OpenWindowError.insecureURL(installerURL.absoluteString)
        }
        if installPrerequisites {
            guard prerequisiteURLs.vcRedistX86.scheme?.lowercased() == "https" else {
                throw OpenWindowError.insecureURL(prerequisiteURLs.vcRedistX86.absoluteString)
            }
            guard prerequisiteURLs.vcRedistX64.scheme?.lowercased() == "https" else {
                throw OpenWindowError.insecureURL(prerequisiteURLs.vcRedistX64.absoluteString)
            }
        }

        // 1. Ensure bottle exists and msync is enabled before installing Steam.
        var bottle = try bottleManager.load(named: name)
        if !bottle.msync {
            bottle = try bottleManager.update(named: name) { $0.msync = true }
        }

        let lock = try bottleManager.acquireLock(named: name, nonBlocking: true)
        defer { lock.unlock() }

        let bottleDir = try paths.bottleDirectory(named: name)
        let driveC = try paths.bottleDriveC(named: name)
        try paths.assertContained(driveC, within: bottleDir)

        // 2. Restart wineserver so it picks up WINEMSYNC=1 before prerequisites or Steam run.
        try await processManager.kill(bottle: name, runtime: runtime)
        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        // 3. Write merged compat DB atomically before launching any Wine process.
        let db = try resolveCompatDB()
        try CompatDB.writeMerged(bottle: bottle, paths: paths, baseDB: compatDB)

        let downloadsDir = paths.downloadsDirectory
        try paths.ensureDirectoryExists(downloadsDir)

        let userTempDir = try paths.bottleUserTempDirectory(named: name, user: bottle.effectiveWindowsUser())
        try paths.assertContained(userTempDir, within: bottleDir)
        try paths.ensureDirectoryExists(userTempDir)
        let sanitizedUser = userTempDir.deletingLastPathComponent().lastPathComponent

        // 4. Install Microsoft VC++ 2015-2022 x86 then x64 silently before Steam.
        if installPrerequisites {
            // TODO: Install Core Fonts, Asian Fonts, and d3dcompiler_47 (x86 + x64) prerequisites (see docs/teardown/steam.md).
            let prerequisites: [(label: String, logLabel: String, url: URL, cacheFile: URL)] = [
                ("VC++ 2015-2022 x86", "vc-redist-x86", prerequisiteURLs.vcRedistX86, paths.vcRedistX86File),
                ("VC++ 2015-2022 x64", "vc-redist-x64", prerequisiteURLs.vcRedistX64, paths.vcRedistX64File),
            ]
            for prereq in prerequisites {
                try await installVCRedistPrerequisite(
                    label: prereq.label,
                    logLabel: prereq.logLabel,
                    url: prereq.url,
                    cacheFile: prereq.cacheFile,
                    downloadsDir: downloadsDir,
                    minimumSize: minimumInstallerSize,
                    bottle: bottle,
                    bottleDir: bottleDir,
                    userTempDir: userTempDir,
                    sanitizedUser: sanitizedUser,
                    runtime: runtime,
                    d3dmetal: d3dmetal,
                    compatDB: db,
                    progress: progress
                )
            }
        }

        // 5. Download and verify SteamSetup.exe.
        let installerDestination = paths.steamInstallerFile
        try paths.assertContainedInFootprint(installerDestination)

        progress?(SteamInstallProgress(
            phase: .downloading,
            fractionCompleted: 0.0,
            message: "Downloading Steam installer from \(installerURL.host ?? "CDN")..."
        ))

        try await downloadFile(
            from: installerURL,
            to: installerDestination,
            in: downloadsDir,
            label: "Steam installer",
            progress: progress
        )

        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        progress?(SteamInstallProgress(
            phase: .verifying,
            fractionCompleted: nil,
            message: "Verifying Steam installer..."
        ))

        let verification = try PEVerifier.verify(
            fileAt: installerDestination,
            minimumSizeBytes: minimumInstallerSize
        )

        let signerSummary = verification.signerSubjects.isEmpty
            ? "none"
            : verification.signerSubjects.joined(separator: ", ")
        Self.logger.info(
            "Verified Steam installer: size=\(verification.fileSizeBytes, privacy: .public) sha256=\(verification.sha256, privacy: .public) hasAuthenticode=\(verification.hasAuthenticodeTable, privacy: .public) valveSigned=\(verification.isValveSigned, privacy: .public) signers=\(signerSummary, privacy: .public)"
        )

        if verification.hasAuthenticodeTable && !verification.isValveSigned {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Installer Authenticode signature is not from Valve (signers: \(signerSummary))"
            )
        }

        progress?(SteamInstallProgress(
            phase: .verifying,
            fractionCompleted: 1.0,
            message: verification.isValveSigned
                ? "Verified Valve Authenticode signature (sha256: \(verification.sha256))"
                : "Verified PE header (sha256: \(verification.sha256))"
        ))

        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        // 6. Stage SteamSetup.exe into user Temp and run silently without blocking on auto-started steam.exe.
        progress?(SteamInstallProgress(
            phase: .installing,
            fractionCompleted: nil,
            message: "Installing Steam into bottle '\(name)'..."
        ))

        let (windowsInstallerPath, result) = try await stageAndRunExecutable(
            cachedFile: installerDestination,
            filename: "SteamSetup.exe",
            bottle: bottle,
            bottleDir: bottleDir,
            userTempDir: userTempDir,
            sanitizedUser: sanitizedUser,
            runtime: runtime,
            d3dmetal: d3dmetal,
            compatDB: db,
            arguments: ["/S"],
            extraOverrides: WineEnvironmentOverrides(
                graphicsBackend: .wined3d,
                includeCompatDB: false,
                env: ["WINE_WAIT_CHILD_PIPE_IGNORE": "steam.exe"]
            ),
            logLabel: "steam-install"
        )

        // 7. Verify exit status and that steam.exe was actually created.
        guard result.terminationStatus == 0 else {
            let snippet = readLogTail(at: result.logFileURL)
            throw OpenWindowError.processExitedWithError(
                executable: windowsInstallerPath,
                exitCode: result.terminationStatus,
                stderrSnippet: snippet
            )
        }

        guard try steamExecutableURL(inBottle: name) != nil else {
            throw OpenWindowError.installerVerificationFailed(
                reason: "Steam installer completed without creating steam.exe."
            )
        }

        progress?(SteamInstallProgress(
            phase: .finished,
            fractionCompleted: 1.0,
            message: "Steam installed in bottle '\(name)'"
        ))

        return verification
    }

    /// Launches the Steam client inside bottle `name`.
    public func launchSteam(
        inBottle name: String,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent? = nil,
        config: SteamLaunchConfiguration = .init(),
        environmentOverrides: WineEnvironmentOverrides = .init()
    ) async throws -> TrackedProcess {
        let bottle = try bottleManager.load(named: name)
        let bottleDir = try paths.bottleDirectory(named: name)
        let driveC = try paths.bottleDriveC(named: name)

        guard let steamURL = try steamExecutableURL(inBottle: name) else {
            throw OpenWindowError.steamNotInstalled(bottle: name)
        }

        let executable = windowsExecutablePath(for: steamURL, relativeTo: driveC)
        let db = try resolveCompatDB()
        try CompatDB.writeMerged(bottle: bottle, paths: paths, baseDB: compatDB)
        // Steam and the games it starts read Retina mode from the registry at process start.
        try await bottleManager.applyRetinaMode(bottle: name, runtime: runtime, d3dmetal: d3dmetal)
        let compatEntry = db.resolve(exeName: "steam.exe", steamAppID: nil)
        let perGame = bottle.perGameOverride(exeName: "steam.exe", steamAppID: nil)

        let environment = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: compatEntry,
            perGameOverride: perGame,
            overrides: environmentOverrides,
            d3dmetal: d3dmetal
        )

        let arguments = (compatEntry?.arguments ?? [])
            + (perGame?.arguments ?? [])
            + config.extraArguments

        return try await processManager.launch(
            bottle: bottle,
            runtime: runtime,
            executable: executable,
            arguments: arguments,
            workingDirectory: steamURL.deletingLastPathComponent(),
            environment: environment,
            logLabel: "steam"
        )
    }

    /// Discovers installed Steam games across all C:-mapped Steam library folders in bottle `name`.
    public func installedGames(inBottle name: String) throws -> [SteamGame] {
        let bottleDir = try paths.bottleDirectory(named: name)
        try assertDirectoryExists(bottleDir, bottleName: name)

        let driveC = try paths.bottleDriveC(named: name)
        try paths.assertContained(driveC, within: bottleDir)

        let primaryCandidates: [(url: URL, windowsPath: String)] = [
            (
                driveC.appendingPathComponent("Program Files (x86)/Steam", isDirectory: true),
                "C:\\Program Files (x86)\\Steam"
            ),
            (
                driveC.appendingPathComponent("Program Files/Steam", isDirectory: true),
                "C:\\Program Files\\Steam"
            ),
        ]

        var primaryFolders: [(url: URL, windowsPath: String)] = []
        for candidate in primaryCandidates {
            try paths.assertContained(candidate.url, within: driveC)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.url.path, isDirectory: &isDir),
               isDir.boolValue
            {
                primaryFolders.append(candidate)
            }
        }

        guard !primaryFolders.isEmpty else {
            return []
        }

        var libraries: [(hostURL: URL, windowsPath: String)] = []
        var seenLibraryKeys = Set<String>()

        func appendLibrary(hostURL: URL, windowsPath: String) {
            let key = libraryDeduplicationKey(for: hostURL)
            if seenLibraryKeys.insert(key).inserted {
                libraries.append((hostURL: hostURL, windowsPath: windowsPath))
            }
        }

        for primary in primaryFolders {
            appendLibrary(hostURL: primary.url, windowsPath: primary.windowsPath)

            let vdfCandidates = [
                primary.url.appendingPathComponent("steamapps/libraryfolders.vdf", isDirectory: false),
                primary.url.appendingPathComponent("config/libraryfolders.vdf", isDirectory: false),
            ]

            for vdfURL in vdfCandidates {
                try paths.assertContained(vdfURL, within: driveC)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: vdfURL.path, isDirectory: &isDir),
                      !isDir.boolValue
                else {
                    continue
                }

                let parsed = try VDFParser.parse(fileAt: vdfURL)
                let foldersObject = parsed.object(forKey: "libraryfolders") ?? parsed

                for entry in foldersObject.entries {
                    let rawPath: String?
                    switch entry.value {
                    case .object(let libObj):
                        rawPath = libObj.string(forKey: "path")
                    case .string(let legacyPath):
                        // Legacy VDF stores library slots under numeric keys ("1", "2", ...),
                        // alongside non-path metadata keys such as "TimeNextStatsReport".
                        rawPath = Int(entry.key) != nil ? legacyPath : nil
                    }

                    guard let windowsPath = rawPath,
                          let resolvedHostURL = try resolveWindowsDriveCPath(windowsPath, driveC: driveC)
                    else {
                        continue
                    }

                    appendLibrary(hostURL: resolvedHostURL, windowsPath: windowsPath)
                }
                break
            }
        }

        var gamesByAppID: [Int: SteamGame] = [:]

        for library in libraries {
            let steamappsDir = library.hostURL.appendingPathComponent("steamapps", isDirectory: true)
            try paths.assertContained(steamappsDir, within: driveC)

            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: steamappsDir.path, isDirectory: &isDir),
                  isDir.boolValue
            else {
                continue
            }

            let contents: [URL]
            do {
                contents = try FileManager.default.contentsOfDirectory(
                    at: steamappsDir,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                throw OpenWindowError.ioError(
                    operation: "list",
                    path: steamappsDir.path,
                    underlying: error.localizedDescription
                )
            }

            let manifests = contents
                .filter { appIDFromManifestFilename($0.lastPathComponent) != nil }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            let commonDir = steamappsDir.appendingPathComponent("common", isDirectory: true)

            for manifestURL in manifests {
                try paths.assertContained(manifestURL, within: steamappsDir)
                guard let filenameAppID = appIDFromManifestFilename(manifestURL.lastPathComponent) else {
                    continue
                }

                let acf = try VDFParser.parse(fileAt: manifestURL)
                let appState = acf.object(forKey: "AppState") ?? acf

                let appID = appState.int(forKey: "appid") ?? filenameAppID
                guard appID > 0 else { continue }

                let rawName = appState.string(forKey: "name")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let gameName = (rawName?.isEmpty == false ? rawName : nil) ?? "App \(appID)"
                let installDir = appState.string(forKey: "installdir") ?? ""
                let sizeOnDisk = appState.uint64(forKey: "SizeOnDisk") ?? 0
                let stateFlags = appState.int(forKey: "StateFlags")

                let hostInstallURL = resolveGameInstallURL(
                    installDir: installDir,
                    commonDir: commonDir
                )

                let game = SteamGame(
                    appID: appID,
                    name: gameName,
                    installDir: installDir,
                    sizeOnDisk: sizeOnDisk,
                    libraryPath: library.windowsPath,
                    hostInstallURL: hostInstallURL,
                    stateFlags: stateFlags
                )

                if let existing = gamesByAppID[appID] {
                    if existing.hostInstallURL == nil && game.hostInstallURL != nil {
                        gamesByAppID[appID] = game
                    }
                } else {
                    gamesByAppID[appID] = game
                }
            }
        }

        return gamesByAppID.values.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.appID < rhs.appID
        }
    }

    /// Launches a Steam game (`appID`) inside bottle `name` via `steam.exe`.
    public func launchGame(
        appID: Int,
        inBottle name: String,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent? = nil,
        mode: SteamGameLaunchMode = .applaunch,
        config: SteamLaunchConfiguration = .init(),
        environmentOverrides: WineEnvironmentOverrides = .init()
    ) async throws -> TrackedProcess {
        let bottle = try bottleManager.load(named: name)
        let bottleDir = try paths.bottleDirectory(named: name)
        let driveC = try paths.bottleDriveC(named: name)

        guard let steamURL = try steamExecutableURL(inBottle: name) else {
            throw OpenWindowError.steamNotInstalled(bottle: name)
        }

        let executable = windowsExecutablePath(for: steamURL, relativeTo: driveC)
        let db = try resolveCompatDB()
        try CompatDB.writeMerged(bottle: bottle, paths: paths, baseDB: compatDB)
        let compatEntry = db.resolve(exeName: nil, steamAppID: appID)
        let perGame = bottle.perGameOverride(exeName: nil, steamAppID: appID)

        // steam.exe -applaunch hands the request to a running Steam, or becomes the Steam client
        // when none runs, so it gets the bottle environment only. The game's compat and per-game
        // settings reach the game's own processes through the runtime hook, which matches the
        // app ID Steam puts in their environment (runtime/BACKENDS.md). Launch arguments still
        // travel with -applaunch.
        let environment = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            overrides: environmentOverrides,
            d3dmetal: d3dmetal
        )

        let compatArgs = compatEntry?.arguments ?? []
        let perGameArgs = perGame?.arguments ?? []
        let tailArgs = compatArgs + perGameArgs + config.extraArguments

        let arguments: [String]
        switch mode {
        case .applaunch:
            arguments = ["-applaunch", "\(appID)"] + tailArgs
        case .uri:
            arguments = ["steam://rungameid/\(appID)"] + tailArgs
        }

        return try await processManager.launch(
            bottle: bottle,
            runtime: runtime,
            executable: executable,
            arguments: arguments,
            workingDirectory: steamURL.deletingLastPathComponent(),
            environment: environment,
            logLabel: "steam-\(appID)"
        )
    }

    // MARK: - Private Helpers

    private func resolveCompatDB() throws -> CompatDB {
        if let compatDB {
            return compatDB
        }
        return try CompatDB.load(paths: paths)
    }

    private func installVCRedistPrerequisite(
        label: String,
        logLabel: String,
        url: URL,
        cacheFile: URL,
        downloadsDir: URL,
        minimumSize: UInt64,
        bottle: BottleConfig,
        bottleDir: URL,
        userTempDir: URL,
        sanitizedUser: String,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?,
        compatDB: CompatDB,
        progress: (@Sendable (SteamInstallProgress) -> Void)?
    ) async throws {
        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }
        guard url.scheme?.lowercased() == "https" else {
            throw OpenWindowError.insecureURL(url.absoluteString)
        }
        try paths.assertContainedInFootprint(cacheFile)

        progress?(SteamInstallProgress(
            phase: .downloading,
            fractionCompleted: 0.0,
            message: "Downloading \(label) from \(url.host ?? "CDN")..."
        ))

        try await downloadFile(
            from: url,
            to: cacheFile,
            in: downloadsDir,
            label: label,
            progress: progress
        )

        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        progress?(SteamInstallProgress(
            phase: .verifying,
            fractionCompleted: nil,
            message: "Verifying \(label)..."
        ))

        let verification = try PEVerifier.verify(
            fileAt: cacheFile,
            minimumSizeBytes: minimumSize
        )
        let signerSummary = verification.signerSubjects.isEmpty
            ? "none"
            : verification.signerSubjects.joined(separator: ", ")
        Self.logger.info(
            "Verified \(label, privacy: .public): size=\(verification.fileSizeBytes, privacy: .public) sha256=\(verification.sha256, privacy: .public) hasAuthenticode=\(verification.hasAuthenticodeTable, privacy: .public) microsoftSigned=\(verification.isMicrosoftSigned, privacy: .public) signers=\(signerSummary, privacy: .public)"
        )

        if verification.hasAuthenticodeTable && !verification.signerSubjects.isEmpty && !verification.isMicrosoftSigned {
            throw OpenWindowError.installerVerificationFailed(
                reason: "\(label) Authenticode signature is not from Microsoft (signers: \(signerSummary))"
            )
        }

        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        progress?(SteamInstallProgress(
            phase: .installing,
            fractionCompleted: nil,
            message: "Installing \(label) into bottle '\(bottle.name)'..."
        ))

        let (windowsPath, result) = try await stageAndRunExecutable(
            cachedFile: cacheFile,
            filename: cacheFile.lastPathComponent,
            bottle: bottle,
            bottleDir: bottleDir,
            userTempDir: userTempDir,
            sanitizedUser: sanitizedUser,
            runtime: runtime,
            d3dmetal: d3dmetal,
            compatDB: compatDB,
            arguments: ["/install", "/quiet", "/norestart"],
            extraOverrides: WineEnvironmentOverrides(
                graphicsBackend: .wined3d,
                includeCompatDB: false
            ),
            logLabel: logLabel
        )

        // POSIX Process.terminationStatus uses 8-bit WEXITSTATUS (0...255), so Windows VC++
        // exit codes 3010 (0x0BC2, reboot required) and 1638 (0x0666, newer version installed)
        // truncate on macOS to 194 (3010 & 0xFF) and 102 (1638 & 0xFF).
        let acceptedExitCodes: Set<Int32> = [0, 3010, 3010 & 0xFF, 1638, 1638 & 0xFF]
        guard acceptedExitCodes.contains(result.terminationStatus) else {
            let snippet = readLogTail(at: result.logFileURL)
            throw OpenWindowError.processExitedWithError(
                executable: windowsPath,
                exitCode: result.terminationStatus,
                stderrSnippet: snippet
            )
        }
    }

    private func stageAndRunExecutable(
        cachedFile: URL,
        filename: String,
        bottle: BottleConfig,
        bottleDir: URL,
        userTempDir: URL,
        sanitizedUser: String,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent?,
        compatDB: CompatDB,
        arguments: [String],
        extraOverrides: WineEnvironmentOverrides,
        logLabel: String
    ) async throws -> (windowsPath: String, result: ProcessExitResult) {
        let stagedFile = userTempDir.appendingPathComponent(filename, isDirectory: false)
        try paths.assertContained(stagedFile, within: bottleDir)
        defer { try? FileManager.default.removeItem(at: stagedFile) }

        try copyFile(from: cachedFile, to: stagedFile)

        let windowsPath = "C:\\users\\\(sanitizedUser)\\Temp\\\(filename)"
        let compatEntry = compatDB.resolve(exeName: filename, steamAppID: nil)
        let perGame = bottle.perGameOverride(exeName: filename, steamAppID: nil)
        let environment = WineEnvironment.build(
            bottle: bottle,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: compatEntry,
            perGameOverride: perGame,
            overrides: extraOverrides,
            d3dmetal: d3dmetal
        )

        let result: ProcessExitResult
        do {
            result = try await processManager.runAndWait(
                bottle: bottle,
                runtime: runtime,
                executable: windowsPath,
                arguments: arguments,
                workingDirectory: userTempDir,
                environment: environment,
                logLabel: logLabel
            )
        } catch is CancellationError {
            throw OpenWindowError.cancelled
        }

        return (windowsPath, result)
    }

    private func assertDirectoryExists(_ url: URL, bottleName: String) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw OpenWindowError.bottleNotFound(bottleName)
        }
    }

    private func downloadFile(
        from sourceURL: URL,
        to destination: URL,
        in downloadsDir: URL,
        label: String,
        progress: (@Sendable (SteamInstallProgress) -> Void)?
    ) async throws {
        let stagingURL = downloadsDir.appendingPathComponent(
            "\(destination.lastPathComponent).part-\(UUID().uuidString)",
            isDirectory: false
        )
        try paths.assertContained(stagingURL, within: downloadsDir)
        defer { try? FileManager.default.removeItem(at: stagingURL) }

        var request = URLRequest(url: sourceURL)
        request.timeoutInterval = 120

        let asyncBytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (asyncBytes, response) = try await session.bytes(for: request)
        } catch is CancellationError {
            throw OpenWindowError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw OpenWindowError.cancelled
        } catch {
            if Task.isCancelled {
                throw OpenWindowError.cancelled
            }
            throw OpenWindowError.downloadFailed(
                url: sourceURL.absoluteString,
                reason: error.localizedDescription
            )
        }

        if let finalScheme = response.url?.scheme?.lowercased(), finalScheme != "https" {
            throw OpenWindowError.insecureURL(response.url?.absoluteString ?? sourceURL.absoluteString)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenWindowError.downloadFailed(
                url: sourceURL.absoluteString,
                reason: "Unexpected non-HTTP response"
            )
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw OpenWindowError.downloadFailed(
                url: sourceURL.absoluteString,
                reason: "HTTP status \(httpResponse.statusCode)"
            )
        }

        guard FileManager.default.createFile(atPath: stagingURL.path, contents: nil) else {
            throw OpenWindowError.ioError(
                operation: "create",
                path: stagingURL.path,
                underlying: "Unable to create temporary download file"
            )
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: stagingURL)
        } catch {
            throw OpenWindowError.ioError(
                operation: "open",
                path: stagingURL.path,
                underlying: error.localizedDescription
            )
        }

        var handleClosed = false
        defer {
            if !handleClosed {
                try? handle.close()
            }
        }

        let expectedBytes = response.expectedContentLength
        let chunkSize = 64 * 1024
        var buffer = Data()
        buffer.reserveCapacity(chunkSize)
        var receivedBytes: Int64 = 0
        var lastReportedBytes: Int64 = 0

        do {
            for try await byte in asyncBytes {
                if Task.isCancelled {
                    throw OpenWindowError.cancelled
                }
                buffer.append(byte)
                if buffer.count >= chunkSize {
                    try writeBuffer(buffer, to: handle, path: stagingURL.path)
                    receivedBytes += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)

                    if receivedBytes - lastReportedBytes >= 131_072 {
                        lastReportedBytes = receivedBytes
                        let fraction: Double? = expectedBytes > 0
                            ? min(1.0, Double(receivedBytes) / Double(expectedBytes))
                            : nil
                        progress?(SteamInstallProgress(
                            phase: .downloading,
                            fractionCompleted: fraction,
                            message: "Downloading \(label) (\(receivedBytes) bytes)..."
                        ))
                    }
                }
            }

            if Task.isCancelled {
                throw OpenWindowError.cancelled
            }

            if !buffer.isEmpty {
                try writeBuffer(buffer, to: handle, path: stagingURL.path)
                receivedBytes += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: false)
            }

            try handle.close()
            handleClosed = true
        } catch let error as OpenWindowError {
            throw error
        } catch is CancellationError {
            throw OpenWindowError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw OpenWindowError.cancelled
        } catch {
            if Task.isCancelled {
                throw OpenWindowError.cancelled
            }
            throw OpenWindowError.downloadFailed(
                url: sourceURL.absoluteString,
                reason: error.localizedDescription
            )
        }

        progress?(SteamInstallProgress(
            phase: .downloading,
            fractionCompleted: 1.0,
            message: "Downloaded \(label) (\(receivedBytes) bytes)"
        ))

        try paths.assertContainedInFootprint(destination)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(
                    destination,
                    withItemAt: stagingURL,
                    backupItemName: nil,
                    options: []
                )
            } else {
                try FileManager.default.moveItem(at: stagingURL, to: destination)
            }
        } catch {
            throw OpenWindowError.ioError(
                operation: "move",
                path: destination.path,
                underlying: error.localizedDescription
            )
        }
    }

    private func writeBuffer(_ buffer: Data, to handle: FileHandle, path: String) throws {
        do {
            try handle.write(contentsOf: buffer)
        } catch {
            throw OpenWindowError.ioError(
                operation: "write",
                path: path,
                underlying: error.localizedDescription
            )
        }
    }

    private func copyFile(from source: URL, to destination: URL) throws {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw OpenWindowError.ioError(
                operation: "copy",
                path: destination.path,
                underlying: error.localizedDescription
            )
        }
    }

    private func readLogTail(at url: URL, maxBytes: Int = 2048) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ""
        }
        defer { try? handle.close() }
        guard let endOffset = try? handle.seekToEnd() else {
            return ""
        }
        let startOffset = endOffset > UInt64(maxBytes) ? endOffset - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: startOffset)
        guard let data = try? handle.readToEnd() else {
            return ""
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func windowsExecutablePath(for fileURL: URL, relativeTo driveC: URL) -> String {
        let resolvedBase = driveC.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let resolvedTarget = fileURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if resolvedTarget.starts(with: resolvedBase) {
            let relative = resolvedTarget.dropFirst(resolvedBase.count)
            return "C:\\" + relative.joined(separator: "\\")
        }

        let base = driveC.standardizedFileURL.pathComponents
        let target = fileURL.standardizedFileURL.pathComponents
        if target.starts(with: base) {
            let relative = target.dropFirst(base.count)
            return "C:\\" + relative.joined(separator: "\\")
        }

        return fileURL.path
    }

    private func resolveWindowsDriveCPath(_ rawPath: String, driveC: URL) throws -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let chars = Array(trimmed)
        guard chars.count >= 2, chars[1] == ":" else {
            return nil
        }

        let driveLetter = String(chars[0]).lowercased()
        guard driveLetter == "c" else {
            // Non-C: Windows drives (e.g. D:\, Z:\) are safely ignored.
            return nil
        }

        if chars.count > 2, chars[2] != "\\", chars[2] != "/" {
            return nil
        }

        let remainder = String(chars.dropFirst(2))
        let components = remainder
            .split(whereSeparator: { $0 == "\\" || $0 == "/" })
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." }

        var candidate = driveC
        for component in components {
            if component == ".." {
                let parentCandidate = candidate.appendingPathComponent("..", isDirectory: true)
                try paths.assertContained(parentCandidate, within: driveC)
            }
            candidate.appendPathComponent(component, isDirectory: true)
        }

        try paths.assertContained(candidate, within: driveC)
        return candidate
    }

    private func libraryDeduplicationKey(for url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        if let values = try? resolved.resourceValues(forKeys: [.fileResourceIdentifierKey]),
           let identifier = values.fileResourceIdentifier
        {
            return String(describing: identifier)
        }
        return resolved.path.lowercased()
    }

    private func appIDFromManifestFilename(_ filename: String) -> Int? {
        let lower = filename.lowercased()
        guard lower.hasPrefix("appmanifest_"), lower.hasSuffix(".acf") else {
            return nil
        }
        let start = lower.index(lower.startIndex, offsetBy: "appmanifest_".count)
        let end = lower.index(lower.endIndex, offsetBy: -".acf".count)
        guard start < end else { return nil }
        let digits = String(lower[start..<end])
        guard digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let appID = Int(digits), appID > 0 else {
            return nil
        }
        return appID
    }

    private func resolveGameInstallURL(installDir: String, commonDir: URL) -> URL? {
        let trimmed = installDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(":"),
              trimmed != ".",
              trimmed != ".."
        else {
            return nil
        }

        let candidate = commonDir.appendingPathComponent(trimmed, isDirectory: true)
        guard (try? paths.assertContained(candidate, within: commonDir)) != nil else {
            return nil
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir),
              isDir.boolValue
        else {
            return nil
        }

        return candidate
    }
}
