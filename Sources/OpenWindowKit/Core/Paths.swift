import Darwin
import Foundation

/// Defines and enforces Open Window's filesystem footprint (ARCHITECTURE.md §3).
///
/// Every file Open Window reads or writes in user space must reside inside one of the three
/// footprint roots under `homeDirectory`:
/// - `~/Library/Application Support/OpenWindow/`
/// - `~/Library/Caches/OpenWindow/`
/// - `~/Library/Logs/OpenWindow/`
public struct OpenWindowPaths: Sendable, Hashable {
    public static let live = OpenWindowPaths.forHome(FileManager.default.homeDirectoryForCurrentUser)

    /// Bundle identifier embedded in the runtime's Wine loader (`manifest.json` `loaderBundleIdentifier`).
    /// Metal keys its default shader caches under `DARWIN_USER_CACHE_DIR` by this identifier.
    public static let wineLoaderBundleIdentifier = "dev.openwindow.OpenWindow.wineloader"

    public let homeDirectory: URL

    /// macOS-managed per-user cache directory (`getconf DARWIN_USER_CACHE_DIR`), or `nil` when these
    /// paths describe an isolated home. Only `forHome(_:)` with the real home sets it, so tests and
    /// isolated `HOME` runs can never reach the user's real Metal caches.
    public let darwinUserCacheDirectory: URL?

    public init(homeDirectory: URL, darwinUserCacheDirectory: URL? = nil) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.darwinUserCacheDirectory = darwinUserCacheDirectory?.standardizedFileURL
    }

    /// Paths for `home`, attaching the system `DARWIN_USER_CACHE_DIR` only when `home` is the
    /// current user's real home directory (`accountHomeDirectory()`).
    public static func forHome(_ home: URL) -> OpenWindowPaths {
        let isRealHome = accountHomeDirectory().map {
            home.resolvingSymlinksInPath().standardizedFileURL.path
                == $0.resolvingSymlinksInPath().standardizedFileURL.path
        } ?? false
        return OpenWindowPaths(
            homeDirectory: home,
            darwinUserCacheDirectory: isRealHome ? systemDarwinUserCacheDirectory() : nil
        )
    }

    /// The account's home from the user database. Unlike `FileManager.homeDirectoryForCurrentUser`,
    /// it ignores `HOME` and `CFFIXED_USER_HOME`, so an isolated home is never mistaken for it.
    public static func accountHomeDirectory() -> URL? {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
    }

    /// Reads `_CS_DARWIN_USER_CACHE_DIR`; `nil` if unavailable.
    public static func systemDarwinUserCacheDirectory() -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count)
        guard length > 0, length <= buffer.count else { return nil }
        let path = String(cString: buffer)
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Metal's default cache for Open Window's Wine processes:
    /// `DARWIN_USER_CACHE_DIR/dev.openwindow.OpenWindow.wineloader`. The exe-keyed `d3dm/<exe>` and
    /// `dxmt/<exe>` siblings can be shared with CrossOver and are never Open Window's to delete.
    public var wineLoaderMetalCacheDirectory: URL? {
        darwinUserCacheDirectory?.appendingPathComponent(Self.wineLoaderBundleIdentifier, isDirectory: true)
    }

    // MARK: - §3 Footprint Roots

    public var applicationSupportRoot: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/OpenWindow", isDirectory: true)
    }

    public var cachesRoot: URL {
        homeDirectory.appendingPathComponent("Library/Caches/OpenWindow", isDirectory: true)
    }

    public var logsRoot: URL {
        homeDirectory.appendingPathComponent("Library/Logs/OpenWindow", isDirectory: true)
    }

    public var allFootprintRoots: [URL] {
        [applicationSupportRoot, cachesRoot, logsRoot]
    }

    // MARK: - Application Support Subpaths

    public var bottlesDirectory: URL {
        applicationSupportRoot.appendingPathComponent("Bottles", isDirectory: true)
    }

    public func bottleDirectory(named name: String) throws -> URL {
        let validName = try Self.validateComponentName(name)
        return bottlesDirectory.appendingPathComponent(validName, isDirectory: true)
    }

    public func bottleConfigFile(named name: String) throws -> URL {
        try bottleDirectory(named: name).appendingPathComponent("bottle.json", isDirectory: false)
    }

    public func bottleLockFile(named name: String) throws -> URL {
        try bottleDirectory(named: name).appendingPathComponent(".lock", isDirectory: false)
    }

    public func bottleDriveC(named name: String) throws -> URL {
        try bottleDirectory(named: name).appendingPathComponent("drive_c", isDirectory: true)
    }

    public func bottleDosDevices(named name: String) throws -> URL {
        try bottleDirectory(named: name).appendingPathComponent("dosdevices", isDirectory: true)
    }

    public func bottleUserTempDirectory(named bottleName: String, user: String) throws -> URL {
        let validBottle = try Self.validateComponentName(bottleName)
        let bottleDir = try bottleDirectory(named: validBottle)
        let sanitizedUser = (try? Self.validateComponentName(user)) ?? "user"
        let tempDir = bottleDir
            .appendingPathComponent("drive_c", isDirectory: true)
            .appendingPathComponent("users", isDirectory: true)
            .appendingPathComponent(sanitizedUser, isDirectory: true)
            .appendingPathComponent("Temp", isDirectory: true)
        try assertContained(tempDir, within: bottleDir)
        return tempDir
    }

    public var componentsDirectory: URL {
        applicationSupportRoot.appendingPathComponent("Components", isDirectory: true)
    }

    public var d3dmetalDirectory: URL {
        componentsDirectory.appendingPathComponent("d3dmetal", isDirectory: true)
    }

    public func d3dmetalVersionDirectory(version: String) throws -> URL {
        let validVersion = try Self.validateComponentName(version)
        return d3dmetalDirectory.appendingPathComponent(validVersion, isDirectory: true)
    }

    public var compatDirectory: URL {
        applicationSupportRoot.appendingPathComponent("compat", isDirectory: true)
    }

    public var userCompatDBFile: URL {
        compatDirectory.appendingPathComponent("compatdb.json", isDirectory: false)
    }

    /// The runtime compat database for one bottle (`OW_COMPATDB`): `compat/merged/<bottle>.json`.
    /// It holds that bottle's per-game entries, so it is per bottle; a shared file would let one
    /// bottle's launch rewrite the rules of processes another running bottle starts later.
    public func mergedCompatDBFile(bottle name: String) throws -> URL {
        let validName = try Self.validateComponentName(name)
        return compatDirectory
            .appendingPathComponent("merged", isDirectory: true)
            .appendingPathComponent("\(validName).json", isDirectory: false)
    }

    public var settingsFile: URL {
        applicationSupportRoot.appendingPathComponent("settings.json", isDirectory: false)
    }

    // MARK: - Caches Subpaths

    public var downloadsDirectory: URL {
        cachesRoot.appendingPathComponent("downloads", isDirectory: true)
    }

    public var steamInstallerFile: URL {
        downloadsDirectory.appendingPathComponent("SteamSetup.exe", isDirectory: false)
    }

    public var vcRedistX86File: URL {
        downloadsDirectory.appendingPathComponent("vc_redist.x86.exe", isDirectory: false)
    }

    public var vcRedistX64File: URL {
        downloadsDirectory.appendingPathComponent("vc_redist.x64.exe", isDirectory: false)
    }

    public var shaderCacheDirectory: URL {
        cachesRoot.appendingPathComponent("shaders", isDirectory: true)
    }

    /// `Caches/OpenWindow/shaders/<bottle>`.
    public func bottleShaderCacheDirectory(named name: String) throws -> URL {
        let validName = try Self.validateComponentName(name)
        return shaderCacheDirectory.appendingPathComponent(validName, isDirectory: true)
    }

    /// `DXMT_SHADER_CACHE_PATH`: `Caches/OpenWindow/shaders/<bottle>/dxmt`.
    public func bottleDXMTShaderCacheDirectory(named name: String) throws -> URL {
        try bottleShaderCacheDirectory(named: name).appendingPathComponent("dxmt", isDirectory: true)
    }

    /// `DXVK_STATE_CACHE_PATH`: `Caches/OpenWindow/shaders/<bottle>/dxvk`.
    public func bottleDXVKStateCacheDirectory(named name: String) throws -> URL {
        try bottleShaderCacheDirectory(named: name).appendingPathComponent("dxvk", isDirectory: true)
    }

    public var headerImageCacheDirectory: URL {
        cachesRoot.appendingPathComponent("headers", isDirectory: true)
    }

    public func headerImageFile(appID: Int) throws -> URL {
        guard appID > 0 else {
            throw OpenWindowError.invalidSettingValue(
                key: "appID",
                value: String(appID),
                expected: "a positive integer (> 0)"
            )
        }
        return headerImageCacheDirectory.appendingPathComponent("\(appID).jpg", isDirectory: false)
    }

    // MARK: - Logs Subpaths

    public func bottleLogsDirectory(named name: String) throws -> URL {
        let validName = try Self.validateComponentName(name)
        return logsRoot.appendingPathComponent(validName, isDirectory: true)
    }

    public func bottleLogFile(named name: String, label: String = "wine") throws -> URL {
        let validLabel = try Self.validateComponentName(label)
        return try bottleLogsDirectory(named: name).appendingPathComponent("\(validLabel).log", isDirectory: false)
    }

    /// `DXVK_LOG_PATH`: `Logs/OpenWindow/<bottle>/dxvk`.
    public func bottleDXVKLogsDirectory(named name: String) throws -> URL {
        try bottleLogsDirectory(named: name).appendingPathComponent("dxvk", isDirectory: true)
    }

    public func bottlePIDsFile(named name: String) throws -> URL {
        try bottleLogsDirectory(named: name).appendingPathComponent(".pids.json", isDirectory: false)
    }

    // MARK: - Validation & Containment

    /// Validates a single directory or filename component (no traversal, separators, leading dots, or control chars).
    public static func validateComponentName(_ name: String) throws -> String {
        guard !name.isEmpty,
              name.count <= 128,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".",
              name != "..",
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(":")
        else {
            throw OpenWindowError.invalidBottleName(name)
        }

        for scalar in name.unicodeScalars {
            if scalar.value == 0 || scalar.value < 0x20 || scalar.value == 0x7F || CharacterSet.controlCharacters.contains(scalar) {
                throw OpenWindowError.invalidBottleName(name)
            }
        }
        return name
    }

    /// Returns `true` iff `url` resolves inside `root` after resolving symlinks on the deepest existing ancestor of both.
    public func isContained(_ url: URL, within root: URL) -> Bool {
        guard let resolvedURL = Self.canonicalComponentsResolvingSymlinks(for: url),
              let resolvedRoot = Self.canonicalComponentsResolvingSymlinks(for: root)
        else {
            return false
        }
        guard resolvedURL.count >= resolvedRoot.count else {
            return false
        }
        return Array(resolvedURL.prefix(resolvedRoot.count)) == resolvedRoot
    }

    public func assertContainedInFootprint(_ url: URL) throws {
        for root in allFootprintRoots where isContained(url, within: root) {
            return
        }
        throw OpenWindowError.pathOutsideFootprint(
            path: url.path,
            allowedRoots: allFootprintRoots.map(\.path)
        )
    }

    public func assertContained(_ url: URL, within root: URL) throws {
        guard isContained(url, within: root) else {
            throw OpenWindowError.pathOutsideFootprint(
                path: url.path,
                allowedRoots: [root.path]
            )
        }
    }

    public func ensureDirectoryExists(_ url: URL) throws {
        try assertContainedInFootprint(url)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw OpenWindowError.ioError(
                operation: "createDirectory",
                path: url.path,
                underlying: error.localizedDescription
            )
        }
        try assertContainedInFootprint(url)
    }

    // MARK: - Private Symlink-Safe Path Canonicalization

    /// Walks path components from `/` resolving symlinks via `lstat`/`readlink` before applying `..`.
    /// This handles macOS `/var` -> `/private/var`, broken symlinks pointing outside roots, and `dir/link/..` escapes.
    private static func canonicalComponentsResolvingSymlinks(for url: URL) -> [String]? {
        let rawPath = url.path
        var queue: [String]
        if rawPath.hasPrefix("/") {
            queue = rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        } else {
            let cwd = FileManager.default.currentDirectoryPath
            queue = (cwd + "/" + rawPath)
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
        }

        var resolved: [String] = []
        var symlinkExpansions = 0
        let maxSymlinkExpansions = 40
        var existingPrefixLength = 0

        while !queue.isEmpty {
            let component = queue.removeFirst()
            if component.isEmpty || component == "." {
                continue
            }
            if component == ".." {
                if !resolved.isEmpty {
                    resolved.removeLast()
                    if existingPrefixLength > resolved.count {
                        existingPrefixLength = resolved.count
                    }
                }
                continue
            }

            let parentExists = existingPrefixLength == resolved.count
            resolved.append(component)
            guard parentExists else {
                continue
            }

            let candidatePath = "/" + resolved.joined(separator: "/")
            var st = stat()
            if lstat(candidatePath, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    symlinkExpansions += 1
                    if symlinkExpansions > maxSymlinkExpansions {
                        return nil
                    }
                    guard let linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: candidatePath) else {
                        return nil
                    }
                    let targetComponents = linkTarget
                        .split(separator: "/", omittingEmptySubsequences: true)
                        .map(String.init)
                    if linkTarget.hasPrefix("/") {
                        resolved.removeAll(keepingCapacity: true)
                        existingPrefixLength = 0
                    } else {
                        resolved.removeLast()
                    }
                    queue.insert(contentsOf: targetComponents, at: 0)
                } else {
                    existingPrefixLength = resolved.count
                }
            }
        }

        // Normalize on-disk case of the deepest real existing prefix (for case-insensitive APFS).
        if existingPrefixLength > 0 {
            let existingPath = "/" + resolved.prefix(existingPrefixLength).joined(separator: "/")
            if let realCString = realpath(existingPath, nil) {
                defer { free(realCString) }
                let realPath = String(cString: realCString)
                let realComponents = realPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                let tail = resolved.dropFirst(existingPrefixLength)
                return realComponents + tail
            }
        }

        return resolved
    }
}
