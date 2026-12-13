import Foundation

/// Matching rule for a compatibility database entry.
public struct CompatMatch: Codable, Sendable, Equatable {
    public var exeName: String?
    public var steamAppID: Int?

    public init(exeName: String? = nil, steamAppID: Int? = nil) {
        self.exeName = exeName
        self.steamAppID = steamAppID
    }
}

/// Per-application or per-game compatibility overrides loaded from `compatdb.json`.
public struct CompatEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var match: CompatMatch
    public var graphicsBackend: GraphicsBackend?
    public var msync: Bool?
    public var avx: Bool?
    public var metalHUD: Bool?
    public var retina: Bool?
    public var env: [String: String]
    public var dllOverrides: [String: String]
    public var arguments: [String]
    /// Arguments the runtime hook (`cxcompatdb.so`) appends to the Windows command line of every
    /// process whose image matches `match.exeName`, including processes another Windows program
    /// creates (Steam starting `steamwebhelper.exe`). `arguments` only reaches processes the launcher
    /// starts itself. Arguments already present are not repeated.
    public var appendArguments: [String]
    public var notes: String?

    public init(
        id: String,
        match: CompatMatch,
        graphicsBackend: GraphicsBackend? = nil,
        msync: Bool? = nil,
        avx: Bool? = nil,
        metalHUD: Bool? = nil,
        retina: Bool? = nil,
        env: [String: String] = [:],
        dllOverrides: [String: String] = [:],
        arguments: [String] = [],
        appendArguments: [String] = [],
        notes: String? = nil
    ) {
        self.id = id
        self.match = match
        self.graphicsBackend = graphicsBackend
        self.msync = msync
        self.avx = avx
        self.metalHUD = metalHUD
        self.retina = retina
        self.env = env
        self.dllOverrides = dllOverrides
        self.arguments = arguments
        self.appendArguments = appendArguments
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case match
        case graphicsBackend
        case msync
        case avx
        case metalHUD
        case retina
        case env
        case dllOverrides
        case arguments
        case appendArguments
        case notes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.match = try container.decode(CompatMatch.self, forKey: .match)
        self.graphicsBackend = try container.decodeIfPresent(GraphicsBackend.self, forKey: .graphicsBackend)
        self.msync = try container.decodeIfPresent(Bool.self, forKey: .msync)
        self.avx = try container.decodeIfPresent(Bool.self, forKey: .avx)
        self.metalHUD = try container.decodeIfPresent(Bool.self, forKey: .metalHUD)
        self.retina = try container.decodeIfPresent(Bool.self, forKey: .retina)
        self.env = try container.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        self.dllOverrides = try container.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? [:]
        self.arguments = try container.decodeIfPresent([String].self, forKey: .arguments) ?? []
        self.appendArguments = try container.decodeIfPresent([String].self, forKey: .appendArguments) ?? []
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes)
    }

    /// Merges `overlay` onto `self`:
    /// - Non-nil scalar properties on `overlay` replace `self`.
    /// - `env` and `dllOverrides` dictionaries are merged with `overlay` winning on key collision.
    /// - Non-empty `overlay.arguments` are appended to `self.arguments`, and likewise `appendArguments`.
    func merging(_ overlay: CompatEntry) -> CompatEntry {
        CompatEntry(
            id: overlay.id,
            match: CompatMatch(
                exeName: overlay.match.exeName ?? match.exeName,
                steamAppID: overlay.match.steamAppID ?? match.steamAppID
            ),
            graphicsBackend: overlay.graphicsBackend ?? graphicsBackend,
            msync: overlay.msync ?? msync,
            avx: overlay.avx ?? avx,
            metalHUD: overlay.metalHUD ?? metalHUD,
            retina: overlay.retina ?? retina,
            env: env.merging(overlay.env) { _, new in new },
            dllOverrides: dllOverrides.merging(overlay.dllOverrides) { _, new in new },
            arguments: overlay.arguments.isEmpty ? arguments : (arguments + overlay.arguments),
            appendArguments: appendArguments + overlay.appendArguments.filter { !appendArguments.contains($0) },
            notes: overlay.notes ?? notes
        )
    }
}

/// Open-source compatibility database (`compatdb.json`).
public struct CompatDB: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var entries: [CompatEntry]

    public init(schemaVersion: Int = 1, entries: [CompatEntry] = []) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    /// Loads the bundled `compatdb.json` from the app bundle or SwiftPM module resources.
    public static func loadBundled() throws -> CompatDB {
        guard let url = bundledDatabaseURL(
            resourceURL: Bundle.main.resourceURL,
            executableURL: Bundle.main.executableURL,
            fallbackModuleURL: {
                Bundle.module.url(forResource: "compatdb", withExtension: "json")
            }
        ) else {
            throw OpenWindowError.compatDBInvalid(
                path: "compatdb.json",
                reason: "Bundled compatdb.json resource was not found."
            )
        }

        return try decodeFile(at: url)
    }

    /// Resolves `compatdb.json` across bundle/executable locations before touching `Bundle.module`,
    /// avoiding SwiftPM's `fatalError` when the resource bundle lives under `Contents/Resources/`.
    static func bundledDatabaseURL(
        resourceURL: URL?,
        executableURL: URL?,
        fallbackModuleURL: () -> URL?
    ) -> URL? {
        let fm = FileManager.default
        let isExistingFile: (URL) -> Bool = { url in
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }

        var searchBases: [(baseURL: URL, relativePaths: [String])] = []
        if let resourceURL {
            searchBases.append((resourceURL, [
                "OpenWindow_OpenWindowKit.bundle/Contents/Resources/compatdb.json",
                "OpenWindow_OpenWindowKit.bundle/compatdb.json",
                "OpenWindowKit_OpenWindowKit.bundle/Contents/Resources/compatdb.json",
                "OpenWindowKit_OpenWindowKit.bundle/compatdb.json",
                "compatdb.json"
            ]))
        }
        if let executableDir = executableURL?.deletingLastPathComponent() {
            searchBases.append((executableDir, [
                "../Resources/OpenWindow_OpenWindowKit.bundle/Contents/Resources/compatdb.json",
                "../Resources/OpenWindow_OpenWindowKit.bundle/compatdb.json",
                "../Resources/compatdb.json",
                "OpenWindow_OpenWindowKit.bundle/Contents/Resources/compatdb.json",
                "OpenWindow_OpenWindowKit.bundle/compatdb.json"
            ]))
        }

        for (baseURL, relativePaths) in searchBases {
            for relativePath in relativePaths {
                let candidate = baseURL
                    .appendingPathComponent(relativePath, isDirectory: false)
                    .standardizedFileURL
                if isExistingFile(candidate) {
                    return candidate
                }
            }
        }

        return fallbackModuleURL()
    }

    /// Loads the bundled compatibility database and merges `paths.userCompatDBFile` if present.
    public static func load(paths: OpenWindowPaths = .live) throws -> CompatDB {
        let bundled = try loadBundled()
        let userFile = paths.userCompatDBFile
        guard FileManager.default.fileExists(atPath: userFile.path) else {
            return bundled
        }
        try paths.assertContainedInFootprint(userFile)
        let userDB = try decodeFile(at: userFile)
        return merged(base: bundled, override: userDB)
    }

    /// Merges `override` on top of `base`.
    ///
    /// Merge rules:
    /// 1. `schemaVersion` is `max(base.schemaVersion, override.schemaVersion)`.
    /// 2. When an entry in `override` shares an `id` with an entry in `base`, it overlays the existing entry in place:
    ///    - Non-nil scalars (`graphicsBackend`, `msync`, `avx`, `metalHUD`, `retina`, `notes`, `match` fields) replace base values.
    ///    - `env` and `dllOverrides` dictionaries are merged key-by-key, with `override` winning on conflicts.
    ///    - `arguments` keeps base arguments if `override.arguments` is empty, otherwise appends `override.arguments` to base arguments.
    /// 3. Entries in `override` whose `id` is not in `base` are appended in order.
    public static func merged(base: CompatDB, override: CompatDB) -> CompatDB {
        var resultEntries = base.entries
        var indexByID: [String: Int] = [:]
        for (idx, entry) in resultEntries.enumerated() {
            indexByID[entry.id] = idx
        }

        for entry in override.entries {
            if let existingIndex = indexByID[entry.id] {
                resultEntries[existingIndex] = resultEntries[existingIndex].merging(entry)
            } else {
                indexByID[entry.id] = resultEntries.count
                resultEntries.append(entry)
            }
        }

        return CompatDB(
            schemaVersion: max(base.schemaVersion, override.schemaVersion),
            entries: resultEntries
        )
    }

    /// Resolves and merges all entries matching `exeName` and/or `steamAppID`.
    ///
    /// Precedence order:
    /// 1. exe-only matches (case-insensitive basename comparison)
    /// 2. appID-only matches
    /// 3. combined exe + appID matches
    /// Within the same specificity tier, later entries win.
    public func resolve(exeName: String? = nil, steamAppID: Int? = nil) -> CompatEntry? {
        let normalizedExe: String? = exeName.flatMap { raw in
            let last = URL(fileURLWithPath: raw.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
            let trimmed = last.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed.lowercased()
        }

        guard normalizedExe != nil || steamAppID != nil else {
            return nil
        }

        var matched: [(specificity: Int, index: Int, entry: CompatEntry)] = []
        for (index, entry) in entries.enumerated() {
            let entryExe: String? = entry.match.exeName.flatMap { raw in
                let last = URL(fileURLWithPath: raw.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
                let trimmed = last.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed.lowercased()
            }
            let entryAppID = entry.match.steamAppID

            let specificity: Int
            switch (entryExe, entryAppID) {
            case let (.some(eExe), .none):
                guard normalizedExe == eExe else { continue }
                specificity = 1
            case let (.none, .some(eAppID)):
                guard steamAppID == eAppID else { continue }
                specificity = 2
            case let (.some(eExe), .some(eAppID)):
                guard normalizedExe == eExe, steamAppID == eAppID else { continue }
                specificity = 3
            case (.none, .none):
                continue
            }

            matched.append((specificity: specificity, index: index, entry: entry))
        }

        guard !matched.isEmpty else {
            return nil
        }

        matched.sort { lhs, rhs in
            if lhs.specificity != rhs.specificity {
                return lhs.specificity < rhs.specificity
            }
            return lhs.index < rhs.index
        }

        var combined = matched[0].entry
        for item in matched.dropFirst() {
            combined = combined.merging(item.entry)
        }
        return combined
    }

    /// Exports a runtime-facing `CompatDB` (`schemaVersion: 1`) ordered highest priority first:
    /// 1. `bottle.perGame` entries (sorted by key)
    /// 2. `userOverride` entries (overlaid onto matching base entries by `id`, ahead of remaining base entries)
    /// 3. Remaining base entries from `self`
    public func mergedForRuntime(
        bottle: BottleConfig,
        userOverride: CompatDB? = nil
    ) -> CompatDB {
        var resultEntries: [CompatEntry] = []
        resultEntries.reserveCapacity(bottle.perGame.count + (userOverride?.entries.count ?? 0) + entries.count)

        // A per-game entry keyed by an executable also carries the database's `appendArguments` and
        // `env` for that executable, with its own values winning. The runtime hook layers every
        // matching entry (BACKENDS.md), and older hooks applied only the first match. A key that is
        // a Steam app ID ("460920" or "steam:460920") becomes a `steamAppID` entry, which the hook
        // matches through the SteamAppId variable Steam gives the game's processes.
        let reference = userOverride.map { Self.merged(base: self, override: $0) } ?? self

        for key in bottle.perGame.keys.sorted() {
            guard let override = bottle.perGame[key] else { continue }
            let match = Self.perGameMatch(for: key)
            let databaseEnv = match.exeName.flatMap { reference.resolve(exeName: $0)?.env } ?? [:]
            let mergedEnv = Self.mergingMetalHUDEnv(
                into: databaseEnv.merging(override.env ?? [:]) { _, perGame in perGame },
                metalHUD: override.metalHUD
            )
            resultEntries.append(
                CompatEntry(
                    id: "per-game:\(key)",
                    match: match,
                    graphicsBackend: override.graphicsBackend,
                    msync: override.msync,
                    avx: override.avx,
                    metalHUD: override.metalHUD,
                    retina: override.retina,
                    env: mergedEnv,
                    dllOverrides: override.dllOverrides ?? [:],
                    arguments: override.arguments ?? [],
                    appendArguments: {
                        let database = match.exeName.flatMap { reference.resolve(exeName: $0)?.appendArguments } ?? []
                        return database + (override.appendArguments ?? []).filter { !database.contains($0) }
                    }()
                )
            )
        }

        var baseByID: [String: CompatEntry] = [:]
        for entry in entries {
            baseByID[entry.id] = entry
        }
        var consumedBaseIDs = Set<String>()
        var userIndexByID: [String: Int] = [:]

        if let userOverride {
            for userEntry in userOverride.entries {
                if let existingIndex = userIndexByID[userEntry.id] {
                    var updated = resultEntries[existingIndex].merging(userEntry)
                    updated.env = Self.mergingMetalHUDEnv(into: updated.env, metalHUD: updated.metalHUD)
                    resultEntries[existingIndex] = updated
                } else if let baseEntry = baseByID[userEntry.id] {
                    consumedBaseIDs.insert(userEntry.id)
                    var updated = baseEntry.merging(userEntry)
                    updated.env = Self.mergingMetalHUDEnv(into: updated.env, metalHUD: updated.metalHUD)
                    userIndexByID[userEntry.id] = resultEntries.count
                    resultEntries.append(updated)
                } else {
                    var copy = userEntry
                    copy.env = Self.mergingMetalHUDEnv(into: copy.env, metalHUD: copy.metalHUD)
                    userIndexByID[userEntry.id] = resultEntries.count
                    resultEntries.append(copy)
                }
            }
        }

        for baseEntry in entries where !consumedBaseIDs.contains(baseEntry.id) {
            var copy = baseEntry
            copy.env = Self.mergingMetalHUDEnv(into: copy.env, metalHUD: copy.metalHUD)
            resultEntries.append(copy)
        }

        return CompatDB(schemaVersion: 1, entries: resultEntries)
    }

    /// Loads `baseDB` (or bundled + `paths.userCompatDBFile`), orders entries highest priority first,
    /// and atomically writes `paths.mergedCompatDBFile(bottle:)` in `CompatDB` schema v1 format.
    @discardableResult
    public static func writeMerged(
        bottle: BottleConfig,
        paths: OpenWindowPaths = .live,
        baseDB: CompatDB? = nil
    ) throws -> URL {
        let doc: CompatDB
        if let baseDB {
            doc = baseDB.mergedForRuntime(bottle: bottle)
        } else {
            let bundled = try loadBundled()
            let userFile = paths.userCompatDBFile
            let userDB: CompatDB?
            if FileManager.default.fileExists(atPath: userFile.path) {
                try paths.assertContainedInFootprint(userFile)
                userDB = try decodeFile(at: userFile)
            } else {
                userDB = nil
            }
            doc = bundled.mergedForRuntime(bottle: bottle, userOverride: userDB)
        }

        let destination = try paths.mergedCompatDBFile(bottle: bottle.name)
        try paths.ensureDirectoryExists(destination.deletingLastPathComponent())
        try paths.assertContainedInFootprint(destination)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let data: Data
        do {
            data = try encoder.encode(doc)
        } catch {
            throw OpenWindowError.ioError(
                operation: "encodeMergedCompatDB",
                path: destination.path,
                underlying: error.localizedDescription
            )
        }

        do {
            try data.write(to: destination, options: [.atomic])
        } catch {
            throw OpenWindowError.ioError(
                operation: "writeMergedCompatDB",
                path: destination.path,
                underlying: error.localizedDescription
            )
        }

        return destination
    }

    private static func mergingMetalHUDEnv(
        into baseEnv: [String: String],
        metalHUD: Bool?
    ) -> [String: String] {
        var merged = baseEnv
        if let metalHUD, merged["MTL_HUD_ENABLED"] == nil {
            merged["MTL_HUD_ENABLED"] = metalHUD ? "1" : "0"
        }
        return merged
    }

    private static func perGameMatch(for key: String) -> CompatMatch {
        if key.lowercased().hasPrefix("steam:") {
            let suffix = String(key.dropFirst("steam:".count))
            if let appID = Int(suffix), appID > 0 {
                return CompatMatch(exeName: nil, steamAppID: appID)
            }
        } else if let appID = Int(key), appID > 0 {
            return CompatMatch(exeName: nil, steamAppID: appID)
        }
        return CompatMatch(exeName: key, steamAppID: nil)
    }

    private static func decodeFile(at url: URL) throws -> CompatDB {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw OpenWindowError.compatDBInvalid(
                path: url.path,
                reason: "Unable to read file: \(error.localizedDescription)"
            )
        }

        let db: CompatDB
        do {
            db = try JSONDecoder().decode(CompatDB.self, from: data)
        } catch {
            throw OpenWindowError.compatDBInvalid(
                path: url.path,
                reason: "Invalid JSON: \(error.localizedDescription)"
            )
        }

        guard db.schemaVersion >= 1 else {
            throw OpenWindowError.compatDBInvalid(
                path: url.path,
                reason: "Unsupported schemaVersion \(db.schemaVersion)."
            )
        }
        return db
    }
}
