import ArgumentParser
import Darwin
import Foundation
import OpenWindowKit

/// Resolves §3 OpenWindowPaths from `CFFIXED_USER_HOME` -> `HOME` -> `.live`.
enum CLIPaths {
    static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> OpenWindowPaths {
        for key in ["CFFIXED_USER_HOME", "HOME"] {
            if let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty
            {
                return OpenWindowPaths.forHome(URL(fileURLWithPath: raw, isDirectory: true))
            }
        }
        return .live
    }
}

/// Deterministic JSON and text output helpers for `ow`.
enum CLIOutput {
    static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func printJSON<T: Encodable>(_ value: T) throws {
        let data = try makeJSONEncoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ValidationError("Unable to encode JSON output as UTF-8.")
        }
        print(text)
    }

    static func printStderr(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }
}

/// CLI argument wrapper for `GraphicsBackend` to avoid retroactive conformances.
enum GraphicsBackendArg: String, ExpressibleByArgument, CaseIterable, Sendable {
    case auto
    case d3dmetal
    case dxmt
    case dxvk
    case wined3d

    var kitValue: GraphicsBackend {
        switch self {
        case .auto: return .auto
        case .d3dmetal: return .d3dmetal
        case .dxmt: return .dxmt
        case .dxvk: return .dxvk
        case .wined3d: return .wined3d
        }
    }
}

/// Resolves user-supplied filesystem paths to standardized directory URLs.
enum CLIPathValidation {
    static func existingDirectoryURL(from rawPath: String, optionName: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ValidationError("Option '\(optionName)' requires a non-empty directory path.")
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw ValidationError("Directory for '\(optionName)' does not exist: \(url.path)")
        }
        return url
    }

    static func validatePositiveInt(_ value: Int, label: String) throws {
        guard value > 0 else {
            throw ValidationError("\(label) must be a positive integer (got \(value)).")
        }
    }
}

/// Interactive confirmation helpers with strict non-TTY safety.
enum CLIConfirmation {
    static var isInteractiveTTY: Bool {
        isatty(STDIN_FILENO) != 0
    }

    static func confirmYesNo(prompt: String, nonInteractiveHint: String) throws {
        guard isInteractiveTTY else {
            throw ValidationError(nonInteractiveHint)
        }
        FileHandle.standardError.write(Data(prompt.utf8))
        fflush(stderr)
        let response = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard response == "y" || response == "yes" else {
            throw ValidationError("Operation cancelled by user.")
        }
    }

    static func confirmExactToken(
        _ expectedToken: String,
        prompt: String,
        nonInteractiveHint: String
    ) throws {
        guard isInteractiveTTY else {
            throw ValidationError(nonInteractiveHint)
        }
        FileHandle.standardError.write(Data(prompt.utf8))
        fflush(stderr)
        let response = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard response == expectedToken else {
            throw ValidationError("Operation cancelled: expected '\(expectedToken)'.")
        }
    }
}
