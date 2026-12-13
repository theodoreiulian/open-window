import Darwin
import Foundation

/// Creates, loads, updates, locks, renames, and deletes Wine bottles under `paths.bottlesDirectory`.
public struct BottleManager: Sendable {
    private static let coreShellFolders = [
        "Desktop",
        "Documents",
        "Downloads",
        "Music",
        "Pictures",
        "Videos"
    ]

    private static let allShellFoldersToSanitize = coreShellFolders + [
        "My Documents",
        "My Music",
        "My Pictures",
        "My Videos"
    ]

    public let paths: OpenWindowPaths
    public let processManager: WineProcessManager
    public let backendStrategy: any GraphicsBackendStrategy
    public let bundleURL: URL

    public init(
        paths: OpenWindowPaths = .live,
        processManager: WineProcessManager? = nil,
        backendStrategy: any GraphicsBackendStrategy = DefaultGraphicsBackendStrategy(),
        bundleURL: URL = Bundle.main.bundleURL
    ) {
        self.paths = paths
        self.processManager = processManager ?? WineProcessManager(paths: paths, bundleURL: bundleURL)
        self.backendStrategy = backendStrategy
        self.bundleURL = bundleURL
    }

    /// Creates a new Wine bottle, initializes it via `wineboot -i`, applies §6 safety isolation, and saves `bottle.json`.
    public func create(
        name: String,
        runtime: WineRuntime,
        initialConfig: BottleConfig? = nil,
        d3dmetal: D3DMetalComponent? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> BottleConfig {
        try AppTranslocation.assertNotTranslocated(bundleURL: bundleURL)

        let validName = try OpenWindowPaths.validateComponentName(name)
        let bottleDir = try paths.bottleDirectory(named: validName)
        try paths.assertContained(bottleDir, within: paths.bottlesDirectory)

        let fm = FileManager.default
        var st = stat()
        if lstat(bottleDir.path, &st) == 0 || fm.fileExists(atPath: bottleDir.path) {
            throw OpenWindowError.bottleAlreadyExists(validName)
        }

        try paths.ensureDirectoryExists(paths.bottlesDirectory)
        try paths.ensureDirectoryExists(bottleDir)

        var lock: BottleFileLock?
        do {
            try Task.checkCancellation()

            let lockURL = try paths.bottleLockFile(named: validName)
            lock = try BottleFileLock.acquire(at: lockURL, bottleName: validName, nonBlocking: true)

            let now = Date()
            var config: BottleConfig
            if var supplied = initialConfig {
                supplied.name = validName
                let windowsUser = try OpenWindowPaths.validateComponentName(
                    supplied.windowsUser ?? BottleConfig.defaultWindowsUser
                )
                // The runtime ignores other names and would fall back to C:\users\crossover.
                guard BottleConfig.isValidRuntimeWindowsUser(windowsUser) else {
                    throw OpenWindowError.invalidSettingValue(
                        key: "windowsUser",
                        value: windowsUser,
                        expected: "1 to 20 characters from A-Z, a-z, 0-9, '.', '_' and '-', not only periods"
                    )
                }
                supplied.windowsUser = windowsUser
                supplied.dllOverrides["winemenubuilder.exe"] = "d"
                supplied.createdAt = now
                supplied.updatedAt = now
                config = supplied
            } else {
                config = BottleConfig(name: validName, createdAt: now, updatedAt: now)
            }

            try writeConfig(config, to: try paths.bottleConfigFile(named: validName))
            try CompatDB.writeMerged(bottle: config, paths: paths)

            progress?("Initializing Wine bottle '\(validName)'...")
            let env = WineEnvironment.build(
                bottle: config,
                bottleDirectory: bottleDir,
                runtime: runtime,
                paths: paths,
                overrides: WineEnvironmentOverrides(
                    graphicsBackend: .wined3d,
                    includeCompatDB: false
                ),
                d3dmetal: d3dmetal,
                strategy: backendStrategy
            )

            let bootResult = try await processManager.runAndWait(
                bottle: config,
                runtime: runtime,
                executable: "wineboot",
                arguments: ["-i"],
                workingDirectory: bottleDir,
                environment: env,
                logLabel: "wineboot"
            )

            guard bootResult.terminationStatus == 0 else {
                let snippet = Self.readTrailingLogSnippet(at: bootResult.logFileURL)
                throw OpenWindowError.processExitedWithError(
                    executable: "wineboot",
                    exitCode: bootResult.terminationStatus,
                    stderrSnippet: snippet
                )
            }

            progress?("Applying bottle safety settings...")
            try applySafetyPostProcessing(bottleDirectory: bottleDir, config: &config)
            config.updatedAt = Date()
            try writeConfig(config, to: try paths.bottleConfigFile(named: validName))

            lock?.unlock()
            lock = nil
            progress?("Bottle '\(validName)' created.")
            return config
        } catch {
            lock?.unlock()
            lock = nil
            try? fm.removeItem(at: bottleDir)
            if let logsDir = try? paths.bottleLogsDirectory(named: validName),
               fm.fileExists(atPath: logsDir.path) {
                try? fm.removeItem(at: logsDir)
            }
            if error is CancellationError {
                throw OpenWindowError.cancelled
            }
            throw error
        }
    }

    /// Enforces §6 safety guarantees on `bottleDirectory`:
    /// - Removes `dosdevices/y:`, `Y:`, `z:`, and `Z:` (including broken symlinks via `lstat`)
    /// - Configures optional `dosdevices/s:` when `config.sharedFolder` is set
    /// - Replaces any shell-folder symlinks under `drive_c/users/*/` with real directories inside the bottle
    /// - Ensures the 6 core shell folders exist as real directories
    /// - Forces `winemenubuilder.exe = "d"` in `config.dllOverrides`
    public func applySafetyPostProcessing(bottleDirectory: URL, config: inout BottleConfig) throws {
        try paths.assertContained(bottleDirectory, within: paths.bottlesDirectory)
        try paths.assertContainedInFootprint(bottleDirectory)

        let fm = FileManager.default
        let dosdevicesDir = bottleDirectory.appendingPathComponent("dosdevices", isDirectory: true)
        try ensureRealDirectory(dosdevicesDir, within: bottleDirectory)

        // Never expose host home or '/' via Y: or Z: drives.
        for driveName in ["y:", "Y:", "z:", "Z:"] {
            let driveURL = dosdevicesDir.appendingPathComponent(driveName, isDirectory: false)
            try removeIfExistsIncludingBrokenSymlink(driveURL)
        }

        // Manage optional shared folder S: drive.
        for sDriveName in ["s:", "S:"] {
            let sDriveURL = dosdevicesDir.appendingPathComponent(sDriveName, isDirectory: false)
            try removeIfExistsIncludingBrokenSymlink(sDriveURL)
        }
        if let sharedFolder = config.sharedFolder {
            let sDriveURL = dosdevicesDir.appendingPathComponent("s:", isDirectory: false)
            do {
                try fm.createSymbolicLink(atPath: sDriveURL.path, withDestinationPath: sharedFolder.path)
            } catch {
                throw OpenWindowError.ioError(
                    operation: "createSymbolicLink",
                    path: sDriveURL.path,
                    underlying: error.localizedDescription
                )
            }
        }

        let driveC = bottleDirectory.appendingPathComponent("drive_c", isDirectory: true)
        try ensureRealDirectory(driveC, within: bottleDirectory)

        let usersDir = driveC.appendingPathComponent("users", isDirectory: true)
        try ensureRealDirectory(usersDir, within: bottleDirectory)

        let existingUserDirs = try realSubdirectories(in: usersDir, bottleDirectory: bottleDirectory)
        let targetUserDirs: [URL]
        if existingUserDirs.isEmpty {
            let defaultUserDir = usersDir.appendingPathComponent(config.effectiveWindowsUser(), isDirectory: true)
            try ensureRealDirectory(defaultUserDir, within: bottleDirectory)
            targetUserDirs = [defaultUserDir]
        } else {
            targetUserDirs = existingUserDirs
        }

        for userDir in targetUserDirs {
            try paths.assertContained(userDir, within: bottleDirectory)
            for folderName in Self.allShellFoldersToSanitize {
                let folderURL = userDir.appendingPathComponent(folderName, isDirectory: true)
                let wasSymlinkOrNonDir = try sanitizePathIfSymlinkOrFile(folderURL)
                if Self.coreShellFolders.contains(folderName) || wasSymlinkOrNonDir {
                    try ensureRealDirectory(folderURL, within: bottleDirectory)
                }
            }
        }

        config.dllOverrides["winemenubuilder.exe"] = "d"
    }

    public func list() throws -> [BottleConfig] {
        let fm = FileManager.default
        let dir = paths.bottlesDirectory
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw OpenWindowError.ioError(
                operation: "contentsOfDirectory",
                path: dir.path,
                underlying: error.localizedDescription
            )
        }

        var bottles: [BottleConfig] = []
        for entry in entries {
            let isSubdir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            guard isSubdir else { continue }
            let configURL = entry.appendingPathComponent("bottle.json", isDirectory: false)
            guard fm.fileExists(atPath: configURL.path) else { continue }
            let config = try load(named: entry.lastPathComponent)
            bottles.append(config)
        }

        return bottles.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func load(named name: String) throws -> BottleConfig {
        let validName = try OpenWindowPaths.validateComponentName(name)
        let bottleDir = try paths.bottleDirectory(named: validName)
        let fm = FileManager.default

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: bottleDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw OpenWindowError.bottleNotFound(validName)
        }

        let configURL = try paths.bottleConfigFile(named: validName)
        guard fm.fileExists(atPath: configURL.path) else {
            throw OpenWindowError.bottleCorrupted(name: validName, reason: "Missing bottle.json.")
        }

        let data: Data
        do {
            data = try Data(contentsOf: configURL)
        } catch {
            throw OpenWindowError.bottleCorrupted(
                name: validName,
                reason: "Unable to read bottle.json: \(error.localizedDescription)"
            )
        }

        do {
            return try Self.makeDecoder().decode(BottleConfig.self, from: data)
        } catch {
            throw OpenWindowError.bottleCorrupted(
                name: validName,
                reason: "Invalid bottle.json: \(error.localizedDescription)"
            )
        }
    }

    public func save(_ config: BottleConfig) throws {
        let validName = try OpenWindowPaths.validateComponentName(config.name)
        let bottleDir = try paths.bottleDirectory(named: validName)
        try paths.assertContained(bottleDir, within: paths.bottlesDirectory)
        try paths.assertContainedInFootprint(bottleDir)

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bottleDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw OpenWindowError.bottleNotFound(validName)
        }

        try writeConfig(config, to: try paths.bottleConfigFile(named: validName))
    }

    public func update(named name: String, _ transform: (inout BottleConfig) throws -> Void) throws -> BottleConfig {
        let lock = try acquireLock(named: name, nonBlocking: true)
        defer { lock.unlock() }

        var config = try load(named: name)
        try transform(&config)
        config.name = try OpenWindowPaths.validateComponentName(name)
        config.updatedAt = Date()
        try save(config)
        return config
    }

    /// winemac reads Retina mode from the bottle's registry
    /// (`HKCU\\Software\\Wine\\Mac Driver\\RetinaMode`) when a process starts, for the whole
    /// bottle; there is no per-application value. This writes `bottle.json`'s `retina` there.
    public func applyRetinaMode(
        bottle name: String,
        runtime: WineRuntime,
        d3dmetal: D3DMetalComponent? = nil
    ) async throws {
        let config = try load(named: name)
        let bottleDir = try paths.bottleDirectory(named: config.name)
        let environment = WineEnvironment.build(
            bottle: config, bottleDirectory: bottleDir, runtime: runtime, paths: paths, d3dmetal: d3dmetal
        )
        let result = try await processManager.runAndWait(
            bottle: config,
            runtime: runtime,
            executable: "reg",
            arguments: ["add", "HKCU\\Software\\Wine\\Mac Driver", "/v", "RetinaMode", "/t", "REG_SZ",
                        "/d", config.retina ? "y" : "n", "/f"],
            environment: environment,
            logLabel: "reg"
        )
        guard result.terminationStatus == 0 else {
            throw OpenWindowError.processExitedWithError(
                executable: "reg", exitCode: result.terminationStatus, stderrSnippet: "see \(result.logFileURL.path)"
            )
        }
    }

    public func setSetting(bottle name: String, key: String, value: String) throws -> BottleConfig {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw OpenWindowError.invalidSettingKey(key)
        }

        return try update(named: name) { config in
            switch trimmedKey {
            case "windowsVersion", "windows_version":
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw OpenWindowError.invalidSettingValue(
                        key: trimmedKey,
                        value: value,
                        expected: "a non-empty Windows version (e.g. win10, win11)"
                    )
                }
                config.windowsVersion = trimmed

            case "graphicsBackend", "backend":
                guard let backend = GraphicsBackend(rawValue: value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
                    let allowed = GraphicsBackend.allCases.map(\.rawValue).joined(separator: ", ")
                    throw OpenWindowError.invalidSettingValue(
                        key: trimmedKey,
                        value: value,
                        expected: "one of: \(allowed)"
                    )
                }
                config.graphicsBackend = backend

            case "msync":
                config.msync = try Self.parseBool(value, key: trimmedKey)

            case "avx":
                config.avx = try Self.parseBool(value, key: trimmedKey)

            case "metalHUD", "metal_hud":
                config.metalHUD = try Self.parseBool(value, key: trimmedKey)

            case "retina":
                config.retina = try Self.parseBool(value, key: trimmedKey)

            case "sharedFolder", "shared_folder":
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                let lowered = trimmed.lowercased()
                if trimmed.isEmpty || lowered == "none" || lowered == "null" || trimmed == "-" {
                    config.sharedFolder = nil
                } else {
                    let expanded = (trimmed as NSString).expandingTildeInPath
                    let folderURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
                    var isDir: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDir), isDir.boolValue else {
                        throw OpenWindowError.invalidSettingValue(
                            key: trimmedKey,
                            value: value,
                            expected: "an existing directory path or 'none'"
                        )
                    }
                    config.sharedFolder = folderURL
                }
                let bottleDir = try paths.bottleDirectory(named: config.name)
                try applySafetyPostProcessing(bottleDirectory: bottleDir, config: &config)

            default:
                if trimmedKey.hasPrefix("env.") {
                    let envKey = String(trimmedKey.dropFirst(4))
                    guard !envKey.isEmpty,
                          !envKey.contains("="),
                          !envKey.hasPrefix("DYLD_")
                    else {
                        throw OpenWindowError.invalidSettingKey(trimmedKey)
                    }
                    config.env[envKey] = value
                } else if trimmedKey.hasPrefix("dll.") {
                    let dllName = String(trimmedKey.dropFirst(4))
                    guard !dllName.isEmpty, !dllName.contains("=") else {
                        throw OpenWindowError.invalidSettingKey(trimmedKey)
                    }
                    if dllName.lowercased() == "winemenubuilder.exe" && value != "d" {
                        throw OpenWindowError.invalidSettingValue(
                            key: trimmedKey,
                            value: value,
                            expected: "'d' (winemenubuilder must remain disabled)"
                        )
                    }
                    config.dllOverrides[dllName] = value
                } else {
                    throw OpenWindowError.invalidSettingKey(trimmedKey)
                }
            }
        }
    }

    public func rename(from oldName: String, to newName: String) async throws -> BottleConfig {
        let validOld = try OpenWindowPaths.validateComponentName(oldName)
        let validNew = try OpenWindowPaths.validateComponentName(newName)

        if validOld == validNew {
            return try load(named: validOld)
        }

        let oldDir = try paths.bottleDirectory(named: validOld)
        let newDir = try paths.bottleDirectory(named: validNew)
        try paths.assertContained(oldDir, within: paths.bottlesDirectory)
        try paths.assertContained(newDir, within: paths.bottlesDirectory)

        let fm = FileManager.default
        var oldIsDir: ObjCBool = false
        guard fm.fileExists(atPath: oldDir.path, isDirectory: &oldIsDir), oldIsDir.boolValue else {
            throw OpenWindowError.bottleNotFound(validOld)
        }
        var newSt = stat()
        if lstat(newDir.path, &newSt) == 0 || fm.fileExists(atPath: newDir.path) {
            throw OpenWindowError.bottleAlreadyExists(validNew)
        }

        let lock = try acquireLock(named: validOld, nonBlocking: true)
        defer { lock.unlock() }

        if await processManager.isRunning(bottle: validOld) {
            throw OpenWindowError.bottleLocked(name: validOld)
        }

        var config = try load(named: validOld)

        do {
            try fm.moveItem(at: oldDir, to: newDir)
        } catch {
            throw OpenWindowError.ioError(
                operation: "renameBottle",
                path: oldDir.path,
                underlying: error.localizedDescription
            )
        }

        let oldLogsDir = try paths.bottleLogsDirectory(named: validOld)
        let newLogsDir = try paths.bottleLogsDirectory(named: validNew)
        if fm.fileExists(atPath: oldLogsDir.path), !fm.fileExists(atPath: newLogsDir.path) {
            try? paths.ensureDirectoryExists(paths.logsRoot)
            try? fm.moveItem(at: oldLogsDir, to: newLogsDir)
        }
        let oldShaders = try paths.bottleShaderCacheDirectory(named: validOld)
        let newShaders = try paths.bottleShaderCacheDirectory(named: validNew)
        if fm.fileExists(atPath: oldShaders.path), !fm.fileExists(atPath: newShaders.path) {
            try? fm.moveItem(at: oldShaders, to: newShaders)
        }
        // The next launch writes compat/merged/<new>.json.
        try? fm.removeItem(at: try paths.mergedCompatDBFile(bottle: validOld))

        config.name = validNew
        config.updatedAt = Date()
        try writeConfig(config, to: try paths.bottleConfigFile(named: validNew))
        return config
    }

    public func delete(named name: String, runtime: WineRuntime?) async throws {
        let validName = try OpenWindowPaths.validateComponentName(name)
        let bottleDir = try paths.bottleDirectory(named: validName)
        try paths.assertContained(bottleDir, within: paths.bottlesDirectory)

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: bottleDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw OpenWindowError.bottleNotFound(validName)
        }

        let lock = try acquireLock(named: validName, nonBlocking: true)
        if await processManager.isRunning(bottle: validName) {
            do {
                try await processManager.kill(bottle: validName, runtime: runtime)
            } catch {
                lock.unlock()
                throw error
            }
        }
        lock.unlock()

        do {
            try fm.removeItem(at: bottleDir)
        } catch {
            throw OpenWindowError.ioError(
                operation: "deleteBottle",
                path: bottleDir.path,
                underlying: error.localizedDescription
            )
        }

        if let logsDir = try? paths.bottleLogsDirectory(named: validName),
           fm.fileExists(atPath: logsDir.path) {
            try? paths.assertContained(logsDir, within: paths.logsRoot)
            try? fm.removeItem(at: logsDir)
        }
        removePerBottleArtifacts(named: validName)
    }

    /// Removes the bottle's merged compat database and its DXMT/DXVK shader caches.
    private func removePerBottleArtifacts(named name: String) {
        let fm = FileManager.default
        if let compatDB = try? paths.mergedCompatDBFile(bottle: name),
           paths.isContained(compatDB, within: paths.compatDirectory) {
            try? fm.removeItem(at: compatDB)
        }
        if let shaders = try? paths.bottleShaderCacheDirectory(named: name),
           paths.isContained(shaders, within: paths.shaderCacheDirectory),
           fm.fileExists(atPath: shaders.path) {
            try? fm.removeItem(at: shaders)
        }
    }

    public func acquireLock(named name: String, nonBlocking: Bool = true) throws -> BottleFileLock {
        let validName = try OpenWindowPaths.validateComponentName(name)
        let bottleDir = try paths.bottleDirectory(named: validName)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bottleDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw OpenWindowError.bottleNotFound(validName)
        }
        let lockURL = try paths.bottleLockFile(named: validName)
        try paths.assertContained(lockURL, within: bottleDir)
        return try BottleFileLock.acquire(at: lockURL, bottleName: validName, nonBlocking: nonBlocking)
    }

    // MARK: - Private Helpers

    private func writeConfig(_ config: BottleConfig, to url: URL) throws {
        try paths.assertContained(url, within: paths.bottlesDirectory)
        let encoder = Self.makeEncoder()
        let data: Data
        do {
            data = try encoder.encode(config)
        } catch {
            throw OpenWindowError.ioError(
                operation: "encodeBottleConfig",
                path: url.path,
                underlying: error.localizedDescription
            )
        }
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw OpenWindowError.ioError(
                operation: "writeBottleConfig",
                path: url.path,
                underlying: error.localizedDescription
            )
        }
    }

    private func removeIfExistsIncludingBrokenSymlink(_ url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return }
        if (st.st_mode & S_IFMT) == S_IFLNK || (st.st_mode & S_IFMT) != S_IFDIR {
            if Darwin.unlink(url.path) != 0 {
                let err = errno
                throw OpenWindowError.ioError(
                    operation: "unlink",
                    path: url.path,
                    underlying: String(cString: strerror(err))
                )
            }
        } else {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw OpenWindowError.ioError(
                    operation: "removeItem",
                    path: url.path,
                    underlying: error.localizedDescription
                )
            }
        }
    }

    /// Removes `url` if `lstat` shows it is a symlink (even broken) or a non-directory file.
    /// Returns `true` if such an entry was removed.
    private func sanitizePathIfSymlinkOrFile(_ url: URL) throws -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFDIR {
            return false
        }
        if Darwin.unlink(url.path) != 0 {
            let err = errno
            throw OpenWindowError.ioError(
                operation: "unlink",
                path: url.path,
                underlying: String(cString: strerror(err))
            )
        }
        return true
    }

    private func ensureRealDirectory(_ url: URL, within bottleDirectory: URL) throws {
        _ = try sanitizePathIfSymlinkOrFile(url)
        try paths.assertContained(url, within: bottleDirectory)
        try paths.ensureDirectoryExists(url)
    }

    private func realSubdirectories(in parent: URL, bottleDirectory: URL) throws -> [URL] {
        let fm = FileManager.default
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: parent.path)
        } catch {
            throw OpenWindowError.ioError(
                operation: "contentsOfDirectory",
                path: parent.path,
                underlying: error.localizedDescription
            )
        }

        var dirs: [URL] = []
        for name in names where !name.hasPrefix(".") {
            let childURL = parent.appendingPathComponent(name, isDirectory: true)
            var st = stat()
            guard lstat(childURL.path, &st) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                // Replace symlinked user directories with real contained directories.
                try removeIfExistsIncludingBrokenSymlink(childURL)
                try ensureRealDirectory(childURL, within: bottleDirectory)
                dirs.append(childURL)
            } else if fileType == S_IFDIR {
                dirs.append(childURL)
            }
        }
        return dirs.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func parseBool(_ value: String, key: String) throws -> Bool {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes", "on":
            return true
        case "false", "0", "no", "off":
            return false
        default:
            throw OpenWindowError.invalidSettingValue(
                key: key,
                value: value,
                expected: "boolean (true/false, 1/0, yes/no)"
            )
        }
    }

    private static func readTrailingLogSnippet(at url: URL, maxLines: Int = 20) -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" {
            lines.removeLast()
        }
        return lines.suffix(maxLines).joined(separator: "\n")
    }
}
