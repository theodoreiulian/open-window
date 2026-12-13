import Darwin
import Foundation

/// Single footprint location entry in a `FootprintReport`.
public struct FootprintItem: Codable, Sendable, Equatable {
    public let name: String
    public let path: String
    public let exists: Bool
    public let sizeBytes: UInt64

    public init(name: String, path: String, exists: Bool, sizeBytes: UInt64) {
        self.name = name
        self.path = path
        self.exists = exists
        self.sizeBytes = sizeBytes
    }
}

/// Summary of disk usage across Open Window's §3 user-space footprint.
public struct FootprintReport: Codable, Sendable, Equatable {
    public let items: [FootprintItem]
    public let totalBytes: UInt64

    public init(items: [FootprintItem], totalBytes: UInt64) {
        self.items = items
        self.totalBytes = totalBytes
    }
}

/// Inspects and cleans up Open Window's §3 filesystem footprint.
public struct CleanupManager: Sendable {
    public let paths: OpenWindowPaths
    public let processManager: WineProcessManager

    public init(paths: OpenWindowPaths = .live, processManager: WineProcessManager? = nil) {
        self.paths = paths
        self.processManager = processManager ?? WineProcessManager(paths: paths)
    }

    /// Computes existence and byte size across the three §3 user-space footprint roots, plus the
    /// macOS-managed Metal cache of Open Window's Wine loader when the paths know `DARWIN_USER_CACHE_DIR`.
    public func footprint() throws -> FootprintReport {
        var roots: [(name: String, url: URL)] = [
            ("Application Support", paths.applicationSupportRoot),
            ("Caches", paths.cachesRoot),
            ("Logs", paths.logsRoot)
        ]
        if let metalCache = paths.wineLoaderMetalCacheDirectory {
            roots.append(("Metal Cache", metalCache))
        }

        var items: [FootprintItem] = []
        var total: UInt64 = 0
        for (name, url) in roots {
            let (exists, size) = try measureDirectoryOrFile(at: url)
            items.append(FootprintItem(name: name, path: url.path, exists: exists, sizeBytes: size))
            total &+= size
        }

        return FootprintReport(items: items, totalBytes: total)
    }

    /// Removes Open Window's caches and logs, or when `all == true`, stops running bottles and removes
    /// all three §3 user-space roots (`Application Support`, `Caches`, and `Logs`).
    ///
    /// Both modes also remove `DARWIN_USER_CACHE_DIR/dev.openwindow.OpenWindow.wineloader`, Metal's cache
    /// for Open Window's Wine loader. The exe-keyed `d3dm/<exe>` and `dxmt/<exe>` caches beside it can be
    /// shared with CrossOver and are never removed.
    ///
    /// Returns the remaining `FootprintReport` after cleanup completes.
    public func uninstall(all: Bool, runtime: WineRuntime? = nil) async throws -> FootprintReport {
        let fm = FileManager.default

        if all {
            await stopAllBottles(runtime: runtime)
        }

        var targetsToRemove: [URL] = [paths.cachesRoot, paths.logsRoot]
        if all {
            targetsToRemove.insert(paths.applicationSupportRoot, at: 0)
        }

        for target in targetsToRemove {
            try paths.assertContainedInFootprint(target)
            var st = stat()
            if lstat(target.path, &st) == 0 || fm.fileExists(atPath: target.path) {
                do {
                    try fm.removeItem(at: target)
                } catch {
                    throw OpenWindowError.ioError(
                        operation: "removeItem",
                        path: target.path,
                        underlying: error.localizedDescription
                    )
                }
            }
        }
        try removeWineLoaderMetalCache()

        return try footprint()
    }

    // MARK: - Private Helpers

    /// Removes exactly `<DARWIN_USER_CACHE_DIR>/dev.openwindow.OpenWindow.wineloader` (a symlink there is
    /// removed as a link, never followed).
    private func removeWineLoaderMetalCache() throws {
        guard let darwinCache = paths.darwinUserCacheDirectory,
              let target = paths.wineLoaderMetalCacheDirectory,
              target.lastPathComponent == OpenWindowPaths.wineLoaderBundleIdentifier,
              target.deletingLastPathComponent().standardizedFileURL.path == darwinCache.standardizedFileURL.path
        else {
            return
        }
        var st = stat()
        guard lstat(target.path, &st) == 0 else { return }
        do {
            try FileManager.default.removeItem(at: target)
        } catch {
            throw OpenWindowError.ioError(
                operation: "removeItem",
                path: target.path,
                underlying: error.localizedDescription
            )
        }
    }

    private func stopAllBottles(runtime: WineRuntime?) async {
        let fm = FileManager.default
        var candidateBottleNames = Set<String>()

        if let bottleEntries = try? fm.contentsOfDirectory(atPath: paths.bottlesDirectory.path) {
            for entry in bottleEntries where !entry.hasPrefix(".") {
                candidateBottleNames.insert(entry)
            }
        }
        if let logEntries = try? fm.contentsOfDirectory(atPath: paths.logsRoot.path) {
            for entry in logEntries where !entry.hasPrefix(".") {
                candidateBottleNames.insert(entry)
            }
        }

        for bottleName in candidateBottleNames.sorted() {
            if await processManager.isRunning(bottle: bottleName) {
                try? await processManager.kill(bottle: bottleName, runtime: runtime)
            }
        }
    }

    private func measureDirectoryOrFile(at url: URL) throws -> (exists: Bool, sizeBytes: UInt64) {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            return (false, 0)
        }

        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return (true, 0)
        }
        if fileType != S_IFDIR {
            return (true, st.st_size > 0 ? UInt64(st.st_size) : 0)
        }

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else {
            return (true, 0)
        }

        var totalBytes: UInt64 = 0
        for case let itemURL as URL in enumerator {
            let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isSymbolicLink == true {
                continue
            }
            if values?.isRegularFile == true, let size = values?.fileSize, size > 0 {
                totalBytes &+= UInt64(size)
            }
        }
        return (true, totalBytes)
    }
}
