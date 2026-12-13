import Darwin
import Foundation

/// Per-game settings stored inside a bottle's `bottle.json`.
public struct PerGameOverride: Codable, Sendable, Equatable {
    public var graphicsBackend: GraphicsBackend?
    public var msync: Bool?
    public var avx: Bool?
    public var metalHUD: Bool?
    public var retina: Bool?
    public var dllOverrides: [String: String]?
    public var env: [String: String]?
    /// Arguments `steam.exe -applaunch` (or `ow run`) passes to the game when Open Window starts it.
    public var arguments: [String]?
    /// Arguments the runtime hook appends to the command line of every matching process, including
    /// processes Steam starts itself (see `CompatEntry.appendArguments`).
    public var appendArguments: [String]?

    public init(
        graphicsBackend: GraphicsBackend? = nil,
        msync: Bool? = nil,
        avx: Bool? = nil,
        metalHUD: Bool? = nil,
        retina: Bool? = nil,
        dllOverrides: [String: String]? = nil,
        env: [String: String]? = nil,
        arguments: [String]? = nil,
        appendArguments: [String]? = nil
    ) {
        self.graphicsBackend = graphicsBackend
        self.msync = msync
        self.avx = avx
        self.metalHUD = metalHUD
        self.retina = retina
        self.dllOverrides = dllOverrides
        self.env = env
        self.arguments = arguments
        self.appendArguments = appendArguments
    }

    func merging(_ overlay: PerGameOverride) -> PerGameOverride {
        let mergedDLLs: [String: String]?
        switch (dllOverrides, overlay.dllOverrides) {
        case let (.some(base), .some(top)):
            mergedDLLs = base.merging(top) { _, new in new }
        case let (.some(base), .none):
            mergedDLLs = base
        case let (.none, .some(top)):
            mergedDLLs = top
        case (.none, .none):
            mergedDLLs = nil
        }

        let mergedEnv: [String: String]?
        switch (env, overlay.env) {
        case let (.some(base), .some(top)):
            mergedEnv = base.merging(top) { _, new in new }
        case let (.some(base), .none):
            mergedEnv = base
        case let (.none, .some(top)):
            mergedEnv = top
        case (.none, .none):
            mergedEnv = nil
        }

        let mergedArgs: [String]?
        if let overlayArgs = overlay.arguments {
            mergedArgs = overlayArgs
        } else {
            mergedArgs = arguments
        }

        let mergedAppend: [String]?
        switch (appendArguments, overlay.appendArguments) {
        case let (.some(base), .some(top)):
            mergedAppend = base + top.filter { !base.contains($0) }
        case let (base, top):
            mergedAppend = top ?? base
        }

        return PerGameOverride(
            graphicsBackend: overlay.graphicsBackend ?? graphicsBackend,
            msync: overlay.msync ?? msync,
            avx: overlay.avx ?? avx,
            metalHUD: overlay.metalHUD ?? metalHUD,
            retina: overlay.retina ?? retina,
            dllOverrides: mergedDLLs,
            env: mergedEnv,
            arguments: mergedArgs,
            appendArguments: mergedAppend
        )
    }
}

/// Persistent configuration for a Wine bottle (`bottle.json`).
public struct BottleConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var schemaVersion: Int
    public var name: String
    /// Name passed to Wine as `USER`. Wine exposes it as `WINEUSERNAME`, and Open Window stages
    /// installers in `C:\users\<name>\Temp`. New bottles store `defaultWindowsUser` so the macOS
    /// login name never reaches Windows programs. `nil` only for bottles created before this field
    /// existed; they keep the name they always ran with (see `effectiveWindowsUser(hostUser:)`).
    /// The launcher also passes it as `OW_WINDOWS_USER`, so the runtime's `GetUserName()` and profile
    /// folder use it; legacy bottles keep the fork's `crossover` profile (see `runtimeWindowsUser`).
    public var windowsUser: String?
    public var windowsVersion: String
    public var graphicsBackend: GraphicsBackend
    public var msync: Bool
    public var avx: Bool
    public var metalHUD: Bool
    public var retina: Bool
    public var sharedFolder: URL?
    public var dllOverrides: [String: String]
    public var env: [String: String]
    public var perGame: [String: PerGameOverride]
    public var createdAt: Date
    public var updatedAt: Date

    /// Neutral Windows user name for new bottles.
    public static let defaultWindowsUser = "user"

    public init(
        schemaVersion: Int = 1,
        name: String,
        windowsUser: String? = BottleConfig.defaultWindowsUser,
        windowsVersion: String = "win10",
        graphicsBackend: GraphicsBackend = .auto,
        msync: Bool = true,
        avx: Bool = true,
        metalHUD: Bool = false,
        retina: Bool = false,
        sharedFolder: URL? = nil,
        dllOverrides: [String: String] = ["winemenubuilder.exe": "d"],
        env: [String: String] = [:],
        perGame: [String: PerGameOverride] = [:],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.windowsUser = windowsUser
        self.windowsVersion = windowsVersion
        self.graphicsBackend = graphicsBackend
        self.msync = msync
        self.avx = avx
        self.metalHUD = metalHUD
        self.retina = retina
        self.sharedFolder = sharedFolder
        self.dllOverrides = dllOverrides
        self.env = env
        self.perGame = perGame
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case name
        case windowsUser
        case windowsVersion
        case graphicsBackend
        case msync
        case avx
        case metalHUD
        case retina
        case sharedFolder
        case dllOverrides
        case env
        case perGame
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.name = try container.decode(String.self, forKey: .name)
        self.windowsUser = try container.decodeIfPresent(String.self, forKey: .windowsUser)
        self.windowsVersion = try container.decodeIfPresent(String.self, forKey: .windowsVersion) ?? "win10"
        self.graphicsBackend = try container.decodeIfPresent(GraphicsBackend.self, forKey: .graphicsBackend) ?? .auto
        self.msync = try container.decodeIfPresent(Bool.self, forKey: .msync) ?? true
        self.avx = try container.decodeIfPresent(Bool.self, forKey: .avx) ?? true
        self.metalHUD = try container.decodeIfPresent(Bool.self, forKey: .metalHUD) ?? false
        self.retina = try container.decodeIfPresent(Bool.self, forKey: .retina) ?? false
        self.sharedFolder = try container.decodeIfPresent(URL.self, forKey: .sharedFolder)
        self.dllOverrides = try container.decodeIfPresent([String: String].self, forKey: .dllOverrides)
            ?? ["winemenubuilder.exe": "d"]
        self.env = try container.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        self.perGame = try container.decodeIfPresent([String: PerGameOverride].self, forKey: .perGame) ?? [:]
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    /// The Windows user name this bottle runs with: the stored `windowsUser` when it is a valid path
    /// component, otherwise, for bottles created before the field existed, the sanitized macOS login
    /// name they used until now. Falls back to `defaultWindowsUser`.
    public func effectiveWindowsUser(hostUser: String = NSUserName()) -> String {
        if let windowsUser, let valid = try? OpenWindowPaths.validateComponentName(windowsUser) {
            return valid
        }
        return (try? OpenWindowPaths.validateComponentName(hostUser)) ?? Self.defaultWindowsUser
    }

    /// Whether the runtime accepts `name` as `OW_WINDOWS_USER` (runtime/patches/wine-user-name.patch):
    /// 1 to 20 characters from `A-Z`, `a-z`, `0-9`, `.`, `_` and `-`, not only periods.
    public static func isValidRuntimeWindowsUser(_ name: String) -> Bool {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-".unicodeScalars)
        let scalars = name.unicodeScalars
        return (1...20).contains(scalars.count)
            && scalars.allSatisfy { allowed.contains($0) }
            && !scalars.allSatisfy { $0 == "." }
    }

    /// Value for `OW_WINDOWS_USER`, which sets the runtime's `GetUserName()` and `C:\users\<name>`.
    /// `nil` for bottles created before `windowsUser` existed: the launcher leaves the variable unset,
    /// so the runtime keeps their `crossover` profile (CrossOver Hack 12735).
    public var runtimeWindowsUser: String? {
        guard let windowsUser, Self.isValidRuntimeWindowsUser(windowsUser) else { return nil }
        return windowsUser
    }

    /// Resolves per-game overrides from `perGame` by executable name and/or Steam App ID.
    ///
    /// Lookup checks case-insensitive exe basename matches and `"steam:<appID>"` / `"<appID>"` keys.
    /// When both match, the `steamAppID` override takes precedence over the `exeName` override.
    public func perGameOverride(exeName: String?, steamAppID: Int?) -> PerGameOverride? {
        var exeMatch: PerGameOverride?
        if let exeName {
            let normalizedExe = URL(fileURLWithPath: exeName.replacingOccurrences(of: "\\", with: "/"))
                .lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if !normalizedExe.isEmpty {
                for (key, value) in perGame {
                    let normalizedKey = URL(fileURLWithPath: key.replacingOccurrences(of: "\\", with: "/"))
                        .lastPathComponent
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    if normalizedKey == normalizedExe {
                        exeMatch = value
                        break
                    }
                }
            }
        }

        var appIDMatch: PerGameOverride?
        if let steamAppID {
            let candidateKeys = ["steam:\(steamAppID)", "\(steamAppID)"]
            for candidate in candidateKeys {
                if let direct = perGame[candidate] {
                    appIDMatch = direct
                    break
                }
                if let ci = perGame.first(where: { $0.key.caseInsensitiveCompare(candidate) == .orderedSame })?.value {
                    appIDMatch = ci
                    break
                }
            }
        }

        switch (exeMatch, appIDMatch) {
        case let (.some(exeOv), .some(appOv)):
            return exeOv.merging(appOv)
        case let (.some(exeOv), .none):
            return exeOv
        case let (.none, .some(appOv)):
            return appOv
        case (.none, .none):
            return nil
        }
    }
}

/// Advisory exclusive POSIX `flock` guard for a bottle's `.lock` file.
public final class BottleFileLock: @unchecked Sendable {
    public let lockFileURL: URL
    private let stateLock = NSLock()
    private var fileDescriptor: Int32

    private init(lockFileURL: URL, fileDescriptor: Int32) {
        self.lockFileURL = lockFileURL
        self.fileDescriptor = fileDescriptor
    }

    public static func acquire(at url: URL, bottleName: String, nonBlocking: Bool = true) throws -> BottleFileLock {
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd < 0 {
            let err = errno
            throw OpenWindowError.ioError(
                operation: "open",
                path: url.path,
                underlying: String(cString: strerror(err))
            )
        }

        let operation = nonBlocking ? (LOCK_EX | LOCK_NB) : LOCK_EX
        while true {
            if flock(fd, operation) == 0 {
                return BottleFileLock(lockFileURL: url, fileDescriptor: fd)
            }
            let err = errno
            if err == EINTR {
                continue
            }
            Darwin.close(fd)
            if err == EWOULDBLOCK || err == EAGAIN {
                throw OpenWindowError.bottleLocked(name: bottleName)
            }
            throw OpenWindowError.ioError(
                operation: "flock",
                path: url.path,
                underlying: String(cString: strerror(err))
            )
        }
    }

    public func unlock() {
        stateLock.lock()
        let fd = fileDescriptor
        fileDescriptor = -1
        stateLock.unlock()

        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        _ = Darwin.close(fd)
    }

    deinit {
        unlock()
    }
}
