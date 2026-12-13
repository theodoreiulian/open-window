import Foundation

/// A setting of a per-game override (`bottle.json` `perGame`), as `ow game set` names it.
public enum PerGameSettingKey: Equatable, Sendable, CustomStringConvertible {
    case graphicsBackend
    case metalHUD
    case msync
    case avx
    case retina
    case env(String)
    case dll(String)
    case appendArguments
    case arguments

    /// Parses `backend`, `metalHUD`, `msync`, `avx`, `retina`, `env.NAME`, `dll.NAME`,
    /// `appendArgs` and `args` (case-insensitive, with a few aliases).
    public init(parsing raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("env.") {
            let name = String(trimmed.dropFirst(4))
            guard PerGameSettings.isValidEnvironmentName(name) else {
                throw OpenWindowError.invalidSettingValue(key: raw, value: name, expected: "a variable name of letters, digits and _")
            }
            self = .env(name)
            return
        }
        if lower.hasPrefix("dll.") {
            let name = String(trimmed.dropFirst(4))
            guard PerGameSettings.isValidDLLName(name) else {
                throw OpenWindowError.invalidSettingValue(key: raw, value: name, expected: "a DLL name such as d3d11")
            }
            self = .dll(name)
            return
        }
        switch lower {
        case "backend", "graphicsbackend", "graphics_backend": self = .graphicsBackend
        case "metalhud", "metal_hud": self = .metalHUD
        case "msync": self = .msync
        case "avx": self = .avx
        case "retina": self = .retina
        case "appendargs", "appendarguments", "append_args": self = .appendArguments
        case "args", "arguments": self = .arguments
        default:
            throw OpenWindowError.invalidSettingValue(
                key: "key", value: raw,
                expected: "backend, metalHUD, msync, avx, retina, env.NAME, dll.NAME, appendArgs or args"
            )
        }
    }

    public var description: String {
        switch self {
        case .graphicsBackend: return "backend"
        case .metalHUD: return "metalHUD"
        case .msync: return "msync"
        case .avx: return "avx"
        case .retina: return "retina"
        case let .env(name): return "env.\(name)"
        case let .dll(name): return "dll.\(name)"
        case .appendArguments: return "appendArgs"
        case .arguments: return "args"
        }
    }

    /// Settings the runtime hook applies inside every process of the game, including the ones Steam
    /// starts. `avx` and `args` take effect only when Open Window starts the process itself (`ow run`,
    /// or `steam.exe -applaunch` for `args`). `retina` and `msync` are bottle-wide, so a per-game value
    /// has no effect: winemac reads Retina mode from the bottle's registry, and MSync is a mode of the
    /// bottle's wineserver that every process must share (`WineEnvironment.build`).
    public var reachesProcessesSteamStarts: Bool {
        switch self {
        case .graphicsBackend, .metalHUD, .env, .dll, .appendArguments: return true
        case .msync, .avx, .retina, .arguments: return false
        }
    }
}

/// Reads and edits per-game overrides. Keys are a Steam app ID ("460920") or an executable name.
public enum PerGameSettings {
    /// The `perGame` key for a game identifier: a Steam app ID (`460920` or `steam:460920`) becomes
    /// `"460920"`, as the app writes it; anything else is an executable basename.
    public static func gameKey(for identifier: String) throws -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.lowercased().hasPrefix("steam:") ? String(trimmed.dropFirst(6)) : trimmed
        if let appID = Int(digits), appID > 0 {
            return String(appID)
        }
        let basename = URL(fileURLWithPath: trimmed.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        guard !basename.isEmpty, !trimmed.lowercased().hasPrefix("steam:") else {
            throw OpenWindowError.invalidSettingValue(
                key: "game", value: identifier, expected: "a Steam app ID or an executable name"
            )
        }
        return basename
    }

    /// The stored override for `identifier`, including a legacy `steam:<appid>` key.
    public static func override(for identifier: String, in bottle: BottleConfig) throws -> PerGameOverride? {
        let key = try gameKey(for: identifier)
        if let value = bottle.perGame[key] { return value }
        if Int(key) != nil { return bottle.perGame["steam:\(key)"] }
        return bottle.perGame.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    /// Applies `value` for `key` to `override`. An empty value clears the setting.
    public static func apply(_ key: PerGameSettingKey, value raw: String, to override: inout PerGameOverride) throws {
        let value = raw.trimmingCharacters(in: .whitespaces)
        switch key {
        case .graphicsBackend:
            if value.isEmpty || value.lowercased() == "auto" {
                override.graphicsBackend = nil
            } else if let backend = GraphicsBackend(rawValue: value.lowercased()) {
                override.graphicsBackend = backend
            } else {
                throw OpenWindowError.invalidSettingValue(
                    key: "backend", value: raw, expected: "auto, d3dmetal, dxmt, dxvk or wined3d"
                )
            }
        case .metalHUD: override.metalHUD = try parseBool(value, key: key)
        case .msync: override.msync = try parseBool(value, key: key)
        case .avx: override.avx = try parseBool(value, key: key)
        case .retina: override.retina = try parseBool(value, key: key)
        case let .env(name):
            guard !name.uppercased().hasPrefix("DYLD_") else {
                throw OpenWindowError.invalidSettingValue(key: "env.\(name)", value: raw, expected: "a variable outside DYLD_*")
            }
            var env = override.env ?? [:]
            env[name] = raw
            override.env = env
        case let .dll(name):
            let order = value.lowercased().replacingOccurrences(of: " ", with: "")
            var dlls = override.dllOverrides ?? [:]
            if order.isEmpty {
                dlls.removeValue(forKey: name)
            } else {
                guard isValidLoadOrder(order) else {
                    throw OpenWindowError.invalidSettingValue(
                        key: "dll.\(name)", value: raw, expected: "n, b, n,b, b,n or d (disabled)"
                    )
                }
                dlls[name] = order
            }
            override.dllOverrides = dlls.isEmpty ? nil : dlls
        case .appendArguments:
            let list = try parseArgumentList(raw)
            override.appendArguments = list.isEmpty ? nil : list
        case .arguments:
            let list = try parseArgumentList(raw)
            override.arguments = list.isEmpty ? nil : list
        }
    }

    /// Clears `key` in `override`, or every setting when `key` is nil.
    public static func reset(_ key: PerGameSettingKey?, in override: inout PerGameOverride) {
        guard let key else {
            override = PerGameOverride()
            return
        }
        switch key {
        case .graphicsBackend: override.graphicsBackend = nil
        case .metalHUD: override.metalHUD = nil
        case .msync: override.msync = nil
        case .avx: override.avx = nil
        case .retina: override.retina = nil
        case let .env(name):
            override.env?.removeValue(forKey: name)
            if override.env?.isEmpty == true { override.env = nil }
        case let .dll(name):
            override.dllOverrides?.removeValue(forKey: name)
            if override.dllOverrides?.isEmpty == true { override.dllOverrides = nil }
        case .appendArguments: override.appendArguments = nil
        case .arguments: override.arguments = nil
        }
    }

    public static func isEmpty(_ override: PerGameOverride) -> Bool {
        override.graphicsBackend == nil
            && override.msync == nil
            && override.avx == nil
            && override.metalHUD == nil
            && override.retina == nil
            && (override.dllOverrides?.isEmpty ?? true)
            && (override.env?.isEmpty ?? true)
            && (override.arguments?.isEmpty ?? true)
            && (override.appendArguments?.isEmpty ?? true)
    }

    /// Stores `override` (or removes it when empty) under the canonical key for `identifier`, drops a
    /// legacy `steam:<appid>` duplicate, and rewrites the bottle's runtime compat file so the next
    /// process of the game, including one a running Steam starts, sees the change.
    @discardableResult
    public static func store(
        _ override: PerGameOverride?,
        for identifier: String,
        bottle name: String,
        manager: BottleManager,
        paths: OpenWindowPaths = .live
    ) throws -> BottleConfig {
        let key = try gameKey(for: identifier)
        let updated = try manager.update(named: name) { config in
            config.perGame.removeValue(forKey: "steam:\(key)")
            if let stale = config.perGame.keys.first(where: {
                $0 != key && $0.caseInsensitiveCompare(key) == .orderedSame
            }) {
                config.perGame.removeValue(forKey: stale)
            }
            if let override, !isEmpty(override) {
                config.perGame[key] = override
            } else {
                config.perGame.removeValue(forKey: key)
            }
        }
        try CompatDB.writeMerged(bottle: updated, paths: paths)
        return updated
    }

    static func isValidEnvironmentName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
        return name.count <= 255 && name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isValidDLLName(_ name: String) -> Bool {
        let forbidden = CharacterSet(charactersIn: "=;, \t/\\")
        return !name.isEmpty && name.count < 128 && name.unicodeScalars.allSatisfy { !forbidden.contains($0) }
    }

    static func isValidLoadOrder(_ order: String) -> Bool {
        ["n", "b", "n,b", "b,n", "d"].contains(order)
    }

    private static func parseBool(_ value: String, key: PerGameSettingKey) throws -> Bool? {
        switch value.lowercased() {
        case "": return nil
        case "true", "on", "yes", "1": return true
        case "false", "off", "no", "0": return false
        default:
            throw OpenWindowError.invalidSettingValue(key: key.description, value: value, expected: "true or false")
        }
    }

    /// A JSON array of strings, or whitespace-separated arguments.
    static func parseArgumentList(_ raw: String) throws -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") {
            guard let data = trimmed.data(using: .utf8),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [String] else {
                throw OpenWindowError.invalidSettingValue(
                    key: "arguments", value: raw, expected: "a JSON array of strings or space-separated arguments"
                )
            }
            return list.filter { !$0.isEmpty }
        }
        return trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }
}
