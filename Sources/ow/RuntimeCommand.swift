import ArgumentParser
import Foundation
import OpenWindowKit

struct RuntimeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "runtime",
        abstract: "Inspect Wine runtime, Rosetta 2, and graphics backend availability.",
        subcommands: [RuntimeInfoCommand.self]
    )
}

struct RuntimeInfoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "info",
        abstract: "Show Rosetta 2, Wine runtime, graphics backend, and D3DMetal status."
    )

    @Flag(name: .customLong("json"), help: "Output JSON.")
    var json: Bool = false

    func run() async throws {
        let paths = CLIPaths.resolve()
        let translocation = AppTranslocation.check()
        let rosetta = await SystemRosettaChecker().check()

        let d3dmetalComponents = try D3DMetalManager(paths: paths).discoverAll()
        let latestD3DMetal = d3dmetalComponents.first

        var locatedRuntime: WineRuntime?
        var runtimeError: String?
        var searchedPaths: [String]?

        do {
            locatedRuntime = try WineRuntime.locate()
        } catch let error as OpenWindowError {
            runtimeError = error.localizedDescription
            if case let .runtimeNotFound(pathsList) = error {
                searchedPaths = pathsList
            }
        } catch {
            runtimeError = error.localizedDescription
        }

        let availableBackends = locatedRuntime?.availableGraphicsBackends(d3dmetal: latestD3DMetal) ?? []

        if json {
            let runtimeDetails = locatedRuntime.map { runtime in
                RuntimeInfoOutput.RuntimeDetails(
                    version: runtime.manifest.version,
                    rootPath: runtime.rootURL.path,
                    source: runtime.source,
                    arch: runtime.manifest.arch,
                    builtAt: runtime.manifest.builtAt,
                    schemaVersion: runtime.manifest.schemaVersion,
                    components: runtime.manifest.components
                )
            }
            let d3dOutputs = d3dmetalComponents.map { component in
                RuntimeInfoOutput.D3DMetalComponentOutput(
                    version: component.version,
                    rootPath: component.rootURL.path,
                    externalPath: component.externalURL.path,
                    winePath: component.wineURL.path,
                    d3dSharedLibraryPath: component.d3dSharedLibraryURL?.path
                )
            }
            let payload = RuntimeInfoOutput(
                translocation: translocation,
                rosetta: rosetta,
                runtime: runtimeDetails,
                runtimeError: runtimeError,
                searchedPaths: searchedPaths,
                availableBackends: availableBackends,
                d3dmetal: RuntimeInfoOutput.D3DMetalSummary(
                    latestVersion: latestD3DMetal?.version,
                    installed: d3dOutputs
                )
            )
            try CLIOutput.printJSON(payload)
            return
        }

        if translocation.isTranslocated {
            print("WARNING: App Translocation Detected!")
            print("  Bundle Path: \(translocation.bundlePath)")
            if let method = translocation.detectionMethod {
                print("  Detection: \(method)")
            }
            print("  Action Required: \(translocation.userGuidance ?? AppTranslocation.guidanceMessage)")
            print("")
        }

        print("App Translocation:")
        print("  Translocated: \(translocation.isTranslocated ? "yes" : "no")")
        print("  Bundle Path: \(translocation.bundlePath)")
        if let method = translocation.detectionMethod {
            print("  Detection Method: \(method)")
        }

        print("Rosetta 2:")
        print("  Apple Silicon: \(rosetta.isAppleSilicon ? "yes" : "no")")
        print("  Rosetta Available: \(rosetta.isRosettaAvailable ? "yes" : "no")")
        print("  Current Process Translated: \(rosetta.isCurrentProcessTranslated ? "yes" : "no")")

        print("Wine Runtime:")
        if let runtime = locatedRuntime {
            print("  Status: found")
            print("  Version: \(runtime.manifest.version)")
            print("  Source: \(runtime.source.rawValue)")
            print("  Root Path: \(runtime.rootURL.path)")
            if let arch = runtime.manifest.arch {
                print("  Arch: \(arch)")
            }
            if !runtime.manifest.components.isEmpty {
                print("  Components:")
                for component in runtime.manifest.components {
                    let licensePart = component.license.map { " (\($0))" } ?? ""
                    print("    - \(component.name) \(component.version)\(licensePart)")
                }
            }
        } else {
            print("  Status: not found")
            if let runtimeError {
                print("  Detail: \(runtimeError)")
            }
        }

        let backendsDesc = availableBackends.isEmpty
            ? "(none)"
            : availableBackends.map(\.rawValue).joined(separator: ", ")
        print("Available Backends: \(backendsDesc)")

        print("D3DMetal:")
        print("  Latest: \(latestD3DMetal?.version ?? "none")")
        if d3dmetalComponents.isEmpty {
            print("  Installed: (none)")
        } else {
            print("  Installed:")
            for component in d3dmetalComponents {
                print("    - \(component.version): \(component.rootURL.path)")
            }
        }
    }
}

private struct RuntimeInfoOutput: Encodable, Sendable {
    struct RuntimeDetails: Encodable, Sendable {
        let version: String
        let rootPath: String
        let source: RuntimeSource
        let arch: String?
        let builtAt: String?
        let schemaVersion: Int?
        let components: [RuntimeComponent]
    }

    struct D3DMetalComponentOutput: Encodable, Sendable {
        let version: String
        let rootPath: String
        let externalPath: String
        let winePath: String
        let d3dSharedLibraryPath: String?
    }

    struct D3DMetalSummary: Encodable, Sendable {
        let latestVersion: String?
        let installed: [D3DMetalComponentOutput]

        private enum CodingKeys: String, CodingKey {
            case latestVersion
            case installed
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(latestVersion, forKey: .latestVersion)
            try container.encode(installed, forKey: .installed)
        }
    }

    let translocation: AppTranslocationStatus
    let rosetta: RosettaStatus
    let runtime: RuntimeDetails?
    let runtimeError: String?
    let searchedPaths: [String]?
    let availableBackends: [GraphicsBackend]
    let d3dmetal: D3DMetalSummary

    private enum CodingKeys: String, CodingKey {
        case translocation
        case rosetta
        case runtime
        case runtimeError
        case searchedPaths
        case availableBackends
        case d3dmetal
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(translocation, forKey: .translocation)
        try container.encode(rosetta, forKey: .rosetta)
        try container.encode(runtime, forKey: .runtime)
        try container.encodeIfPresent(runtimeError, forKey: .runtimeError)
        try container.encodeIfPresent(searchedPaths, forKey: .searchedPaths)
        try container.encode(availableBackends, forKey: .availableBackends)
        try container.encode(d3dmetal, forKey: .d3dmetal)
    }
}
