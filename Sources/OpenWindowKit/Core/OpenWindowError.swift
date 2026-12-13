import Foundation

/// Errors thrown by OpenWindowKit operations.
public enum OpenWindowError: Error, LocalizedError, Sendable, Equatable {
    case pathOutsideFootprint(path: String, allowedRoots: [String])
    case invalidBottleName(String)
    case bottleAlreadyExists(String)
    case bottleNotFound(String)
    case bottleLocked(name: String)
    case bottleCorrupted(name: String, reason: String)
    case runtimeNotFound(searchedPaths: [String])
    case runtimeInvalid(path: String, reason: String)
    case rosettaNotInstalled
    case d3dmetalInvalid(path: String, reason: String)
    case processLaunchFailed(executable: String, reason: String)
    case processExitedWithError(executable: String, exitCode: Int32, stderrSnippet: String)
    case downloadFailed(url: String, reason: String)
    case insecureURL(String)
    case installerVerificationFailed(reason: String)
    case steamNotInstalled(bottle: String)
    case vdfParseError(line: Int, message: String)
    case compatDBInvalid(path: String, reason: String)
    case ioError(operation: String, path: String, underlying: String)
    case invalidSettingKey(String)
    case invalidSettingValue(key: String, value: String, expected: String)
    case appTranslocated(bundlePath: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .pathOutsideFootprint(path, allowedRoots):
            let roots = allowedRoots.joined(separator: ", ")
            return "Path '\(path)' is outside the allowed Open Window directories (\(roots))."
        case let .invalidBottleName(name):
            return "Invalid bottle or component name '\(name)'."
        case let .bottleAlreadyExists(name):
            return "Bottle '\(name)' already exists."
        case let .bottleNotFound(name):
            return "Bottle '\(name)' was not found."
        case let .bottleLocked(name):
            return "Bottle '\(name)' is currently locked by another process."
        case let .bottleCorrupted(name, reason):
            return "Bottle '\(name)' is corrupted: \(reason)"
        case let .runtimeNotFound(searchedPaths):
            let searched = searchedPaths.isEmpty ? "(none)" : searchedPaths.joined(separator: ", ")
            return "Wine runtime not found. Searched: \(searched)."
        case let .runtimeInvalid(path, reason):
            return "Invalid Wine runtime at '\(path)': \(reason)"
        case .rosettaNotInstalled:
            return "Rosetta 2 is required to run x86_64 Windows applications on Apple Silicon, but it is not installed."
        case let .d3dmetalInvalid(path, reason):
            return "Invalid D3DMetal component at '\(path)': \(reason)"
        case let .processLaunchFailed(executable, reason):
            return "Failed to launch '\(executable)': \(reason)"
        case let .processExitedWithError(executable, exitCode, stderrSnippet):
            if stderrSnippet.isEmpty {
                return "'\(executable)' exited with status \(exitCode)."
            }
            return "'\(executable)' exited with status \(exitCode): \(stderrSnippet)"
        case let .downloadFailed(url, reason):
            return "Download failed for '\(url)': \(reason)"
        case let .insecureURL(url):
            return "Refusing non-HTTPS URL '\(url)'."
        case let .installerVerificationFailed(reason):
            return "Installer verification failed: \(reason)"
        case let .steamNotInstalled(bottle):
            return "Steam is not installed in bottle '\(bottle)'."
        case let .vdfParseError(line, message):
            return "VDF parse error on line \(line): \(message)"
        case let .compatDBInvalid(path, reason):
            return "Compatibility database at '\(path)' is invalid: \(reason)"
        case let .ioError(operation, path, underlying):
            return "I/O error during \(operation) at '\(path)': \(underlying)"
        case let .invalidSettingKey(key):
            return "Unknown bottle setting key '\(key)'."
        case let .invalidSettingValue(key, value, expected):
            return "Invalid value '\(value)' for setting '\(key)'. Expected \(expected)."
        case let .appTranslocated(bundlePath):
            return "Open Window is running from a macOS App Translocation path (\(bundlePath)). Move Open Window.app to /Applications and relaunch it before creating bottles or launching Windows apps."
        case .cancelled:
            return "Operation was cancelled."
        }
    }
}
