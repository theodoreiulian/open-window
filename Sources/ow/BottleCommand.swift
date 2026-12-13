import ArgumentParser
import Foundation
import OpenWindowKit

struct BottleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bottle",
        abstract: "Create, inspect, configure, rename, and delete Wine bottles.",
        subcommands: [
            BottleCreateCommand.self,
            BottleListCommand.self,
            BottleDeleteCommand.self,
            BottleRenameCommand.self,
            BottleInfoCommand.self,
            BottleSetCommand.self,
        ]
    )
}

struct BottleCreateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create and initialize a new Wine bottle."
    )

    @Argument(help: "Bottle name.")
    var name: String

    @Option(name: .customLong("windows-version"), help: "Windows version identifier (default: win10).")
    var windowsVersion: String = "win10"

    @Option(name: .customLong("backend"), help: "Graphics translation backend.")
    var backend: GraphicsBackendArg = .auto

    @Flag(inversion: .prefixedNo, help: "Enable msync synchronization.")
    var msync: Bool = true

    @Flag(inversion: .prefixedNo, help: "Advertise AVX instructions under Rosetta.")
    var avx: Bool = true

    @Flag(name: .customLong("metal-hud"), help: "Enable Metal performance HUD.")
    var metalHUD: Bool = false

    @Flag(name: .customLong("retina"), help: "Enable Retina / HiDPI scaling.")
    var retina: Bool = false

    @Option(name: .customLong("shared-folder"), help: "Optional host directory to share inside the bottle as S:.")
    var sharedFolder: String?

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let sharedFolderURL: URL?
        if let sharedFolder {
            sharedFolderURL = try CLIPathValidation.existingDirectoryURL(from: sharedFolder, optionName: "--shared-folder")
        } else {
            sharedFolderURL = nil
        }

        let trimmedWindowsVersion = windowsVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWindowsVersion.isEmpty else {
            throw ValidationError("Option '--windows-version' must not be empty.")
        }

        let runtime = try WineRuntime.locate()
        let d3dmetal = try? D3DMetalManager(paths: paths).latest()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)

        let initialConfig = BottleConfig(
            name: name,
            windowsVersion: trimmedWindowsVersion,
            graphicsBackend: backend.kitValue,
            msync: msync,
            avx: avx,
            metalHUD: metalHUD,
            retina: retina,
            sharedFolder: sharedFolderURL
        )

        let emitProgress = !json
        let created = try await bottleManager.create(
            name: name,
            runtime: runtime,
            initialConfig: initialConfig,
            d3dmetal: d3dmetal
        ) { message in
            if emitProgress {
                print(message)
            }
        }

        if json {
            try CLIOutput.printJSON(created)
        } else {
            let bottlePath = try paths.bottleDirectory(named: created.name).path
            print("Bottle '\(created.name)' ready at \(bottlePath)")
        }
    }
}

struct BottleListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List configured Wine bottles."
    )

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)
        let bottles = try bottleManager.list()

        var entries: [BottleSummaryOutput] = []
        entries.reserveCapacity(bottles.count)
        for bottle in bottles {
            let pids = await processManager.runningPIDs(bottle: bottle.name)
            let path = try paths.bottleDirectory(named: bottle.name).path
            entries.append(
                BottleSummaryOutput(
                    config: bottle,
                    path: path,
                    running: !pids.isEmpty,
                    runningPIDs: pids
                )
            )
        }

        if json {
            try CLIOutput.printJSON(entries)
            return
        }

        if entries.isEmpty {
            print("No bottles found.")
            return
        }

        for entry in entries {
            let status = entry.running
                ? "running (PIDs: \(entry.runningPIDs.map(String.init).joined(separator: ", ")))"
                : "stopped"
            print("\(entry.name)\t\(entry.windowsVersion)\tbackend=\(entry.graphicsBackend.rawValue)\tmsync=\(entry.msync)\t\(status)")
        }
    }
}

struct BottleDeleteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Stop processes and permanently delete a Wine bottle."
    )

    @Argument(help: "Bottle name.")
    var name: String

    @Flag(name: .customLong("yes"), help: "Skip interactive confirmation prompt.")
    var yes: Bool = false

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)

        // Validate name and verify the bottle directory exists before asking for confirmation.
        let validName = try OpenWindowPaths.validateComponentName(name)
        let bottleDir = try paths.bottleDirectory(named: validName)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bottleDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw OpenWindowError.bottleNotFound(validName)
        }

        if !yes {
            try CLIConfirmation.confirmYesNo(
                prompt: "Delete bottle '\(validName)' at '\(bottleDir.path)'? [y/N]: ",
                nonInteractiveHint: "Refusing to delete bottle '\(validName)' in non-interactive mode without '--yes'."
            )
        }

        try await bottleManager.delete(named: validName, runtime: try? WineRuntime.locate())

        if json {
            try CLIOutput.printJSON(BottleDeleteOutput(name: validName, deleted: true))
        } else {
            print("Deleted bottle '\(validName)'.")
        }
    }
}

struct BottleRenameCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rename",
        abstract: "Rename an existing Wine bottle."
    )

    @Argument(help: "Current bottle name.")
    var oldName: String

    @Argument(help: "New bottle name.")
    var newName: String

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)

        let updated = try await bottleManager.rename(from: oldName, to: newName)
        if json {
            try CLIOutput.printJSON(updated)
        } else {
            print("Renamed bottle '\(oldName)' to '\(updated.name)'.")
        }
    }
}

struct BottleInfoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "info",
        abstract: "Show detailed configuration and status for a Wine bottle."
    )

    @Argument(help: "Bottle name.")
    var name: String

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)
        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager, processManager: processManager)

        let config = try bottleManager.load(named: name)
        let bottleDir = try paths.bottleDirectory(named: config.name)
        let pids = await processManager.runningPIDs(bottle: config.name)
        let steamInstalled = (try? steamManager.isSteamInstalled(inBottle: config.name)) ?? false

        if json {
            let output = BottleInfoOutput(
                config: config,
                path: bottleDir.path,
                running: !pids.isEmpty,
                runningPIDs: pids,
                steamInstalled: steamInstalled
            )
            try CLIOutput.printJSON(output)
            return
        }

        print("Name: \(config.name)")
        print("Path: \(bottleDir.path)")
        print("Windows Version: \(config.windowsVersion)")
        print("Graphics Backend: \(config.graphicsBackend.rawValue)")
        print("msync: \(config.msync)")
        print("AVX: \(config.avx)")
        print("Metal HUD: \(config.metalHUD)")
        print("Retina: \(config.retina)")
        print("Shared Folder: \(config.sharedFolder?.path ?? "(none)")")
        print("Steam Installed: \(steamInstalled ? "yes" : "no")")
        print("Running: \(pids.isEmpty ? "no" : "yes (PIDs: \(pids.map(String.init).joined(separator: ", ")))")")

        if !config.dllOverrides.isEmpty {
            print("DLL Overrides:")
            for key in config.dllOverrides.keys.sorted() {
                if let mode = config.dllOverrides[key] {
                    print("  \(key)=\(mode)")
                }
            }
        }
        if !config.env.isEmpty {
            print("Environment:")
            for key in config.env.keys.sorted() {
                if let val = config.env[key] {
                    print("  \(key)=\(val)")
                }
            }
        }
        if !config.perGame.isEmpty {
            print("Per-Game Overrides: \(config.perGame.keys.sorted().joined(separator: ", "))")
        }
    }
}

struct BottleSetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Update a setting on an existing Wine bottle.",
        discussion: """
        Supported keys:
          windowsVersion (or windows_version)   e.g. win10, win11
          graphicsBackend (or backend)          auto, d3dmetal, dxmt, dxvk, wined3d
          msync                                 true/false
          avx                                   true/false
          metalHUD (or metal_hud)               true/false
          retina                                true/false
          sharedFolder (or shared_folder)       existing directory path or 'none'
          env.<KEY>                             bottle environment variable (excluding DYLD_*)
          dll.<NAME>                            DLL override (winemenubuilder.exe must remain 'd')
        """
    )

    @Argument(help: "Bottle name.")
    var name: String

    @Argument(help: "Setting key.")
    var key: String

    @Argument(help: "Setting value.")
    var value: String

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let processManager = WineProcessManager(paths: paths)
        let bottleManager = BottleManager(paths: paths, processManager: processManager)

        let updated = try bottleManager.setSetting(bottle: name, key: key, value: value)
        if key.trimmingCharacters(in: .whitespacesAndNewlines) == "retina" {
            try await bottleManager.applyRetinaMode(
                bottle: updated.name, runtime: try WineRuntime.locate(), d3dmetal: try? D3DMetalManager(paths: paths).latest()
            )
        }
        if json {
            try CLIOutput.printJSON(updated)
        } else {
            print("Updated '\(key)' on bottle '\(updated.name)'.")
        }
    }
}

private struct BottleSummaryOutput: Encodable, Sendable {
    let schemaVersion: Int
    let name: String
    let windowsVersion: String
    let graphicsBackend: GraphicsBackend
    let msync: Bool
    let avx: Bool
    let metalHUD: Bool
    let retina: Bool
    let sharedFolder: URL?
    let dllOverrides: [String: String]
    let env: [String: String]
    let perGame: [String: PerGameOverride]
    let createdAt: Date
    let updatedAt: Date
    let path: String
    let running: Bool
    let runningPIDs: [Int32]

    init(config: BottleConfig, path: String, running: Bool, runningPIDs: [Int32]) {
        self.schemaVersion = config.schemaVersion
        self.name = config.name
        self.windowsVersion = config.windowsVersion
        self.graphicsBackend = config.graphicsBackend
        self.msync = config.msync
        self.avx = config.avx
        self.metalHUD = config.metalHUD
        self.retina = config.retina
        self.sharedFolder = config.sharedFolder
        self.dllOverrides = config.dllOverrides
        self.env = config.env
        self.perGame = config.perGame
        self.createdAt = config.createdAt
        self.updatedAt = config.updatedAt
        self.path = path
        self.running = running
        self.runningPIDs = runningPIDs
    }
}

private struct BottleInfoOutput: Encodable, Sendable {
    let schemaVersion: Int
    let name: String
    let windowsVersion: String
    let graphicsBackend: GraphicsBackend
    let msync: Bool
    let avx: Bool
    let metalHUD: Bool
    let retina: Bool
    let sharedFolder: URL?
    let dllOverrides: [String: String]
    let env: [String: String]
    let perGame: [String: PerGameOverride]
    let createdAt: Date
    let updatedAt: Date
    let path: String
    let running: Bool
    let runningPIDs: [Int32]
    let steamInstalled: Bool

    init(config: BottleConfig, path: String, running: Bool, runningPIDs: [Int32], steamInstalled: Bool) {
        self.schemaVersion = config.schemaVersion
        self.name = config.name
        self.windowsVersion = config.windowsVersion
        self.graphicsBackend = config.graphicsBackend
        self.msync = config.msync
        self.avx = config.avx
        self.metalHUD = config.metalHUD
        self.retina = config.retina
        self.sharedFolder = config.sharedFolder
        self.dllOverrides = config.dllOverrides
        self.env = config.env
        self.perGame = config.perGame
        self.createdAt = config.createdAt
        self.updatedAt = config.updatedAt
        self.path = path
        self.running = running
        self.runningPIDs = runningPIDs
        self.steamInstalled = steamInstalled
    }
}

private struct BottleDeleteOutput: Encodable, Sendable {
    let name: String
    let deleted: Bool
}
