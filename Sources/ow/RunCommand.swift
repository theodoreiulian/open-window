import ArgumentParser
import Foundation
import OpenWindowKit

struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a Windows executable inside a Wine bottle.",
        discussion: "Pass '--' before the Windows executable so trailing flags are forwarded untouched."
    )

    @Argument(help: "Bottle name.")
    var bottle: String

    @Option(name: .customLong("exe-name"), help: "Override executable name for compatibility DB / per-game lookup.")
    var exeName: String?

    @Option(name: .customLong("app-id"), help: "Optional Steam App ID for compatibility DB / per-game lookup.")
    var appID: Int?

    @Option(name: .customLong("backend"), help: "Override graphics translation backend.")
    var backend: GraphicsBackendArg?

    @Flag(name: .customLong("debug"), help: "Enable Wine debug logging.")
    var debug: Bool = false

    @Option(name: .customLong("debug-channels"), help: "Explicit WINEDEBUG channels (implies --debug).")
    var debugChannels: String?

    @Option(name: .customLong("cwd"), help: "Working directory for the launched process.")
    var cwd: String?

    @Flag(name: .customLong("detach"), help: "Launch without waiting for the process to exit.")
    var detach: Bool = false

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    @Argument(help: "Windows executable path or name.")
    var executable: String

    @Argument(parsing: .remaining, help: "Arguments forwarded to the Windows executable.")
    var arguments: [String] = []

    func validate() throws {
        if let appID {
            try CLIPathValidation.validatePositiveInt(appID, label: "--app-id")
        }
    }

    func run() async throws {
        let paths = CLIPaths.resolve()
        let workingDirectory: URL?
        if let cwd {
            workingDirectory = try CLIPathValidation.existingDirectoryURL(from: cwd, optionName: "--cwd")
        } else {
            workingDirectory = nil
        }

        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)
        let config = try bottleManager.load(named: bottle)
        let bottleDir = try paths.bottleDirectory(named: config.name)

        let runtime = try WineRuntime.locate()
        let d3dmetal = try? D3DMetalManager(paths: paths).latest()

        let compatDB = try CompatDB.load(paths: paths)
        let lookupExeName = exeName ?? executable
        let compatEntry = compatDB.resolve(exeName: lookupExeName, steamAppID: appID)
        let perGame = config.perGameOverride(exeName: lookupExeName, steamAppID: appID)

        let envOverrides = WineEnvironmentOverrides(
            graphicsBackend: backend?.kitValue,
            enableDebugLogging: debug || debugChannels != nil,
            debugChannels: debugChannels
        )

        try CompatDB.writeMerged(bottle: config, paths: paths)

        let environment = WineEnvironment.build(
            bottle: config,
            bottleDirectory: bottleDir,
            runtime: runtime,
            paths: paths,
            compatEntry: compatEntry,
            perGameOverride: perGame,
            overrides: envOverrides,
            d3dmetal: d3dmetal
        )

        let mergedArguments = (compatEntry?.arguments ?? [])
            + (perGame?.arguments ?? [])
            + arguments

        if detach {
            let tracked = try await processManager.launch(
                bottle: config,
                runtime: runtime,
                executable: executable,
                arguments: mergedArguments,
                workingDirectory: workingDirectory,
                environment: environment,
                logLabel: sanitizeLogLabel(executable)
            )
            if json {
                let output = RunResultOutput(
                    bottle: config.name,
                    executable: executable,
                    arguments: mergedArguments,
                    pid: tracked.pid,
                    detached: true,
                    terminationStatus: nil,
                    logPath: tracked.logFileURL.path
                )
                try CLIOutput.printJSON(output)
            } else {
                print("Launched '\(executable)' in bottle '\(config.name)' (PID \(tracked.pid), log: \(tracked.logFileURL.path)).")
            }
            return
        }

        let result = try await processManager.runAndWait(
            bottle: config,
            runtime: runtime,
            executable: executable,
            arguments: mergedArguments,
            workingDirectory: workingDirectory,
            environment: environment,
            logLabel: sanitizeLogLabel(executable)
        )

        if json {
            let output = RunResultOutput(
                bottle: config.name,
                executable: executable,
                arguments: mergedArguments,
                pid: result.pid,
                detached: false,
                terminationStatus: result.terminationStatus,
                logPath: result.logFileURL.path
            )
            try CLIOutput.printJSON(output)
        } else if result.terminationStatus != 0 {
            CLIOutput.printStderr("Process '\(executable)' exited with status \(result.terminationStatus). Log: \(result.logFileURL.path)")
        }

        if result.terminationStatus != 0 {
            throw ExitCode(result.terminationStatus)
        }
    }

    private func sanitizeLogLabel(_ executable: String) -> String {
        let base = URL(fileURLWithPath: executable.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        let cleaned = base
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if let valid = try? OpenWindowPaths.validateComponentName(cleaned) {
            return valid
        }
        return "wine"
    }
}

private struct RunResultOutput: Encodable, Sendable {
    let bottle: String
    let executable: String
    let arguments: [String]
    let pid: Int32
    let detached: Bool
    let terminationStatus: Int32?
    let logPath: String

    private enum CodingKeys: String, CodingKey {
        case bottle
        case executable
        case arguments
        case pid
        case detached
        case terminationStatus
        case logPath
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bottle, forKey: .bottle)
        try container.encode(executable, forKey: .executable)
        try container.encode(arguments, forKey: .arguments)
        try container.encode(pid, forKey: .pid)
        try container.encode(detached, forKey: .detached)
        try container.encode(terminationStatus, forKey: .terminationStatus)
        try container.encode(logPath, forKey: .logPath)
    }
}
