import ArgumentParser
import Foundation
import OpenWindowKit

struct GameCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "game",
        abstract: "Show and change per-game overrides in a bottle.",
        discussion: """
        A game is a Steam app ID (460920) or an executable name (Steep.exe). Keys:
          backend               auto, d3dmetal, dxmt, dxvk, wined3d
          metalHUD              true/false
          env.NAME              environment variable for the game's processes
          dll.NAME              DLL load order: n, b, n,b, b,n or d (disabled)
          appendArgs            arguments appended to the game's command line (space-separated or a JSON array)
          msync, avx, retina    true/false
          args                  arguments passed when Open Window starts the game
        backend, metalHUD, env, dll and appendArgs reach every process of the game, including the
        ones Steam starts: the runtime hook matches the app ID from Steam's SteamAppId variable.
        avx and args apply only when Open Window starts the process itself. retina and msync have no
        per-game effect: winemac reads Retina mode from the bottle's registry, and every process must
        use the MSync mode of the bottle's wineserver (ow bottle set <bottle> retina|msync).
        Changes take effect at the game's next start, without restarting Steam.
        """,
        subcommands: [GameGetCommand.self, GameSetCommand.self, GameResetCommand.self]
    )
}

private struct GameContext {
    let paths: OpenWindowPaths
    let manager: BottleManager

    init() {
        paths = CLIPaths.resolve()
        manager = BottleManager(paths: paths, processManager: WineProcessManager(paths: paths))
    }
}

struct GameOverrideOutput: Encodable {
    let bottle: String
    let game: String
    let key: String
    let override: PerGameOverride?
}

private func printOverride(bottle: String, game: String, override: PerGameOverride?, json: Bool) throws {
    let key = try PerGameSettings.gameKey(for: game)
    if json {
        try CLIOutput.printJSON(GameOverrideOutput(bottle: bottle, game: game, key: key, override: override))
        return
    }
    guard let override, !PerGameSettings.isEmpty(override) else {
        print("No per-game override for '\(key)' in bottle '\(bottle)'.")
        return
    }
    print("Per-game override '\(key)' in bottle '\(bottle)':")
    if let backend = override.graphicsBackend { print("  backend: \(backend.rawValue)") }
    if let value = override.metalHUD { print("  metalHUD: \(value)") }
    if let value = override.msync { print("  msync: \(value)") }
    if let value = override.avx { print("  avx: \(value)") }
    if let value = override.retina { print("  retina: \(value)") }
    for (name, value) in (override.env ?? [:]).sorted(by: { $0.key < $1.key }) { print("  env.\(name): \(value)") }
    for (name, value) in (override.dllOverrides ?? [:]).sorted(by: { $0.key < $1.key }) { print("  dll.\(name): \(value)") }
    if let list = override.appendArguments, !list.isEmpty { print("  appendArgs: \(list.joined(separator: " "))") }
    if let list = override.arguments, !list.isEmpty { print("  args: \(list.joined(separator: " "))") }
}

struct GameGetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Show a game's override.")

    @Argument(help: "Bottle name.")
    var bottle: String

    @Argument(help: "Steam app ID or executable name.")
    var game: String

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let context = GameContext()
        let config = try context.manager.load(named: bottle)
        try printOverride(bottle: config.name, game: game,
                          override: try PerGameSettings.override(for: game, in: config), json: json)
    }
}

struct GameSetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Set one key of a game's override. An empty value clears it."
    )

    @Argument(help: "Bottle name.")
    var bottle: String

    @Argument(help: "Steam app ID or executable name.")
    var game: String

    @Argument(help: "Key: backend, metalHUD, msync, avx, retina, env.NAME, dll.NAME, appendArgs or args.")
    var key: String

    @Argument(help: "Value.")
    var value: String

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let context = GameContext()
        let settingKey = try PerGameSettingKey(parsing: key)
        let config = try context.manager.load(named: bottle)
        var override = try PerGameSettings.override(for: game, in: config) ?? PerGameOverride()
        try PerGameSettings.apply(settingKey, value: value, to: &override)
        let updated = try PerGameSettings.store(override, for: game, bottle: config.name,
                                                manager: context.manager, paths: context.paths)
        if settingKey == .retina && !json {
            CLIOutput.printStderr(
                "Note: retina is bottle-wide (winemac reads it from the bottle's registry), so a per-game value "
                    + "has no effect. Use: ow bottle set \(config.name) retina true|false"
            )
        } else if settingKey == .msync && !json {
            CLIOutput.printStderr(
                "Note: msync is bottle-wide (every process must use the mode of the bottle's wineserver), so a "
                    + "per-game value has no effect. Use: ow bottle set \(config.name) msync true|false"
            )
        } else if !settingKey.reachesProcessesSteamStarts && !json {
            CLIOutput.printStderr(
                "Note: \(settingKey) applies only when Open Window starts the process itself (ow run, ow steam run); "
                    + "processes Steam starts keep the bottle's setting."
            )
        }
        try printOverride(bottle: updated.name, game: game,
                          override: try PerGameSettings.override(for: game, in: updated), json: json)
    }
}

struct GameResetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reset",
        abstract: "Clear one key of a game's override, or the whole override."
    )

    @Argument(help: "Bottle name.")
    var bottle: String

    @Argument(help: "Steam app ID or executable name.")
    var game: String

    @Argument(help: "Key to clear. Omit it to remove the whole override.")
    var key: String?

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let context = GameContext()
        let settingKey = try key.map { try PerGameSettingKey(parsing: $0) }
        let config = try context.manager.load(named: bottle)
        var override = try PerGameSettings.override(for: game, in: config) ?? PerGameOverride()
        PerGameSettings.reset(settingKey, in: &override)
        let updated = try PerGameSettings.store(override, for: game, bottle: config.name,
                                                manager: context.manager, paths: context.paths)
        try printOverride(bottle: updated.name, game: game,
                          override: try PerGameSettings.override(for: game, in: updated), json: json)
    }
}
