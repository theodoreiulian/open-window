import ArgumentParser
import Foundation

@main
struct OWCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ow",
        abstract: "Open Window CLI for Wine bottles, runtime inspection, and Windows Steam.",
        version: "0.1.0",
        subcommands: [
            RuntimeCommand.self,
            BottleCommand.self,
            RunCommand.self,
            SteamCommand.self,
            GameCommand.self,
            BenchCommand.self,
            KillCommand.self,
            LogsCommand.self,
            FootprintCommand.self,
            UninstallCommand.self,
        ]
    )
}
