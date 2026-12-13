import ArgumentParser
import Foundation
import OpenWindowKit
import os

struct SteamCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "steam",
        abstract: "Install, inspect, and launch Windows Steam and Steam games.",
        subcommands: [
            SteamInstallCommand.self,
            SteamLaunchCommand.self,
            SteamGamesCommand.self,
            SteamRunCommand.self,
        ]
    )
}

struct SteamInstallCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Download, verify, and install Windows Steam into a bottle."
    )

    @Option(name: .customLong("bottle"), help: "Target bottle name (default: steam).")
    var bottle: String = "steam"

    @Option(name: .customLong("url"), help: "Custom HTTPS installer URL (defaults to official Valve CDN).")
    var url: String?

    @Flag(name: .long, help: "Skip installing Microsoft VC++ 2015-2022 (x86 and x64) prerequisites before Steam.")
    var skipPrerequisites: Bool = false

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let installerURL: URL
        if let rawURL = url {
            guard let parsed = URL(string: rawURL), parsed.scheme != nil else {
                throw ValidationError("Invalid URL '\(rawURL)'.")
            }
            installerURL = parsed
        } else {
            installerURL = SteamManager.defaultInstallerURL
        }

        let runtime = try WineRuntime.locate()
        let d3dmetal = try? D3DMetalManager(paths: paths).latest()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)
        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager, processManager: processManager)

        let emitProgress = !json
        let lastPhase = OSAllocatedUnfairLock<SteamInstallProgress.Phase?>(initialState: nil)

        let verification = try await steamManager.install(
            inBottle: bottle,
            runtime: runtime,
            d3dmetal: d3dmetal,
            installerURL: installerURL,
            progress: { update in
                guard emitProgress else { return }
                let shouldPrint = lastPhase.withLock { prev in
                    if update.phase != .downloading || prev != update.phase {
                        prev = update.phase
                        return true
                    }
                    return update.fractionCompleted == 1.0
                }
                if shouldPrint {
                    print("[\(update.phase.rawValue)] \(update.message)")
                }
            },
            installPrerequisites: !skipPrerequisites
        )

        if json {
            let output = SteamInstallOutput(
                bottle: bottle,
                installed: true,
                verification: verification
            )
            try CLIOutput.printJSON(output)
        } else {
            print("Steam installed in bottle '\(bottle)' (sha256: \(verification.sha256)).")
        }
    }
}

struct SteamLaunchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "launch",
        abstract: "Launch the Windows Steam client in a bottle."
    )

    @Option(name: .customLong("bottle"), help: "Target bottle name (default: steam).")
    var bottle: String = "steam"

    @Option(
        name: .customLong("arg"),
        parsing: .unconditionalSingleValue,
        help: "Extra argument passed to steam.exe (repeatable)."
    )
    var extraArgs: [String] = []

    @Flag(name: .long, help: "Enable Wine debug logging.")
    var debug: Bool = false

    @Option(name: .long, help: "Explicit WINEDEBUG channels (implies --debug).")
    var debugChannels: String?

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let runtime = try WineRuntime.locate()
        let d3dmetal = try? D3DMetalManager(paths: paths).latest()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)
        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager, processManager: processManager)

        let tracked = try await steamManager.launchSteam(
            inBottle: bottle,
            runtime: runtime,
            d3dmetal: d3dmetal,
            config: SteamLaunchConfiguration(extraArguments: extraArgs),
            environmentOverrides: WineEnvironmentOverrides(
                enableDebugLogging: debug || debugChannels != nil,
                debugChannels: debugChannels
            )
        )

        if json {
            try CLIOutput.printJSON(SteamTrackedProcessOutput(tracked: tracked))
        } else {
            print("Launched Steam in bottle '\(tracked.bottleName)' (PID \(tracked.pid), log: \(tracked.logFileURL.path)).")
            print("Note: First Steam launch self-updates from 32-bit (i386) to 64-bit (x86_64) and may take a minute.")
        }
    }
}

struct SteamGamesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "games",
        abstract: "List installed Steam games discovered inside a bottle."
    )

    @Option(name: .customLong("bottle"), help: "Target bottle name (default: steam).")
    var bottle: String = "steam"

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() throws {
        let paths = CLIPaths.resolve()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)
        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager, processManager: processManager)

        let games = try steamManager.installedGames(inBottle: bottle)

        if json {
            try CLIOutput.printJSON(games)
            return
        }

        if games.isEmpty {
            print("No Steam games found in bottle '\(bottle)'.")
            return
        }

        for game in games {
            let sizeText = CLIOutput.formatBytes(game.sizeOnDisk)
            let location = game.hostInstallURL?.path ?? "\(game.libraryPath)\\steamapps\\common\\\(game.installDir)"
            print("\(game.appID)\t\(game.name)\t\(sizeText)\t\(location)")
        }
    }
}

struct SteamRunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Launch an installed Steam game by App ID."
    )

    @Argument(help: "Steam App ID.")
    var appID: Int

    @Option(name: .customLong("bottle"), help: "Target bottle name (default: steam).")
    var bottle: String = "steam"

    @Flag(name: .customLong("uri"), help: "Launch using steam://rungameid/<appid> instead of -applaunch.")
    var uri: Bool = false

    @Option(
        name: .customLong("arg"),
        parsing: .unconditionalSingleValue,
        help: "Extra argument passed to steam.exe (repeatable)."
    )
    var extraArgs: [String] = []

    @Flag(name: .long, help: "Enable Wine debug logging.")
    var debug: Bool = false

    @Option(name: .long, help: "Explicit WINEDEBUG channels (implies --debug).")
    var debugChannels: String?

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func validate() throws {
        try CLIPathValidation.validatePositiveInt(appID, label: "App ID")
    }

    func run() async throws {
        let paths = CLIPaths.resolve()
        let runtime = try WineRuntime.locate()
        let d3dmetal = try? D3DMetalManager(paths: paths).latest()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)
        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager, processManager: processManager)

        let tracked = try await steamManager.launchGame(
            appID: appID,
            inBottle: bottle,
            runtime: runtime,
            d3dmetal: d3dmetal,
            mode: uri ? .uri : .applaunch,
            config: SteamLaunchConfiguration(extraArguments: extraArgs),
            environmentOverrides: WineEnvironmentOverrides(
                enableDebugLogging: debug || debugChannels != nil,
                debugChannels: debugChannels
            )
        )

        if json {
            try CLIOutput.printJSON(SteamTrackedProcessOutput(tracked: tracked))
        } else {
            print("Launched Steam app \(appID) in bottle '\(tracked.bottleName)' (PID \(tracked.pid), log: \(tracked.logFileURL.path)).")
        }
    }
}

private struct SteamInstallOutput: Encodable, Sendable {
    let bottle: String
    let installed: Bool
    let verification: PEVerificationResult
}

private struct SteamTrackedProcessOutput: Encodable, Sendable {
    let pid: Int32
    let bottleName: String
    let executable: String
    let logPath: String
    let startedAt: Date

    init(tracked: TrackedProcess) {
        self.pid = tracked.pid
        self.bottleName = tracked.bottleName
        self.executable = tracked.executable
        self.logPath = tracked.logFileURL.path
        self.startedAt = tracked.startedAt
    }
}
