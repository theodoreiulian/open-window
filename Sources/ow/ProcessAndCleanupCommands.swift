import ArgumentParser
import Foundation
import OpenWindowKit

struct KillCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kill",
        abstract: "Terminate all Wine processes running inside a bottle."
    )

    @Argument(help: "Bottle name.")
    var bottle: String

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let validName = try OpenWindowPaths.validateComponentName(bottle)
        let bottleDir = try paths.bottleDirectory(named: validName)
        let processManager = WineProcessManager(paths: paths)

        var isDir: ObjCBool = false
        let dirExists = FileManager.default.fileExists(atPath: bottleDir.path, isDirectory: &isDir) && isDir.boolValue
        let hasRunning = await processManager.isRunning(bottle: validName)
        guard dirExists || hasRunning else {
            throw OpenWindowError.bottleNotFound(validName)
        }

        try await processManager.kill(bottle: validName, runtime: try? WineRuntime.locate())
        let stillRunning = await processManager.isRunning(bottle: validName)

        if json {
            try CLIOutput.printJSON(KillOutput(bottle: validName, killed: !stillRunning, running: stillRunning))
        } else {
            print("Stopped Wine processes in bottle '\(validName)'.")
        }
    }
}

struct LogsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "Print trailing Wine logs for a bottle."
    )

    @Argument(help: "Bottle name.")
    var bottle: String

    @Option(name: .customLong("lines"), help: "Maximum number of trailing lines to display (default: 200).")
    var lines: Int = 200

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func validate() throws {
        try CLIPathValidation.validatePositiveInt(lines, label: "--lines")
    }

    func run() async throws {
        let paths = CLIPaths.resolve()
        let validName = try OpenWindowPaths.validateComponentName(bottle)
        let bottleDir = try paths.bottleDirectory(named: validName)
        let logsDir = try paths.bottleLogsDirectory(named: validName)
        let fm = FileManager.default

        if !fm.fileExists(atPath: bottleDir.path) && !fm.fileExists(atPath: logsDir.path) {
            throw OpenWindowError.bottleNotFound(validName)
        }

        let processManager = WineProcessManager(paths: paths)
        let text = try await processManager.readLogs(bottle: validName, maxLines: lines)

        if json {
            let lineArray = text.isEmpty ? [] : text.components(separatedBy: "\n")
            let output = LogsOutput(
                bottle: validName,
                maxLines: lines,
                logs: text,
                lines: lineArray
            )
            try CLIOutput.printJSON(output)
            return
        }

        if text.isEmpty {
            print("No logs found for bottle '\(validName)'.")
        } else {
            print(text)
        }
    }
}

struct FootprintCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "footprint",
        abstract: "Report disk usage across Open Window's §3 user-space directories."
    )

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() throws {
        let paths = CLIPaths.resolve()
        let report = try CleanupManager(paths: paths).footprint()

        if json {
            try CLIOutput.printJSON(report)
            return
        }

        for item in report.items {
            let formatted = CLIOutput.formatBytes(item.sizeBytes)
            let sizeDetail = formatted == "\(item.sizeBytes) bytes"
                ? formatted
                : "\(formatted) (\(item.sizeBytes) bytes)"
            let status = item.exists ? sizeDetail : "absent"
            print("\(item.name): \(status) — \(item.path)")
        }
        let totalFormatted = CLIOutput.formatBytes(report.totalBytes)
        let totalDetail = totalFormatted == "\(report.totalBytes) bytes"
            ? totalFormatted
            : "\(totalFormatted) (\(report.totalBytes) bytes)"
        print("Total: \(totalDetail)")
    }
}

struct UninstallCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Remove all Open Window bottles, components, caches, and logs."
    )

    @Flag(name: .customLong("all"), help: "Required confirmation flag to remove all Open Window user-space data.")
    var all: Bool = false

    @Flag(name: .customLong("yes"), help: "Skip interactive 'DELETE' confirmation prompt.")
    var yes: Bool = false

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func validate() throws {
        guard all else {
            throw ValidationError(
                "Missing required flag '--all'. Pass '--all' to confirm removal of all Open Window user data."
            )
        }
    }

    func run() async throws {
        let paths = CLIPaths.resolve()
        if !yes {
            let prompt = [
                "This will permanently delete:",
                "  - \(paths.applicationSupportRoot.path)",
                "  - \(paths.cachesRoot.path)",
                "  - \(paths.logsRoot.path)",
                "Type 'DELETE' to confirm: "
            ].joined(separator: "\n")
            try CLIConfirmation.confirmExactToken(
                "DELETE",
                prompt: prompt,
                nonInteractiveHint: "Refusing to uninstall in non-interactive mode without '--yes'."
            )
        }

        let cleanup = CleanupManager(paths: paths)
        let remaining = try await cleanup.uninstall(all: true, runtime: try? WineRuntime.locate())

        if json {
            try CLIOutput.printJSON(UninstallOutput(uninstalled: true, remaining: remaining))
        } else {
            print("Removed all Open Window user-space data (remaining bytes: \(remaining.totalBytes)).")
        }
    }
}

private struct KillOutput: Encodable, Sendable {
    let bottle: String
    let killed: Bool
    let running: Bool
}

private struct LogsOutput: Encodable, Sendable {
    let bottle: String
    let maxLines: Int
    let logs: String
    let lines: [String]
}

private struct UninstallOutput: Encodable, Sendable {
    let uninstalled: Bool
    let remaining: FootprintReport
}
