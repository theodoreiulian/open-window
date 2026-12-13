import Darwin
import Foundation

/// Result of checking whether the app bundle is running under macOS App Translocation.
public struct AppTranslocationStatus: Codable, Sendable, Equatable {
    public let isTranslocated: Bool
    public let bundlePath: String
    public let detectionMethod: String?
    public let userGuidance: String?

    public init(
        isTranslocated: Bool,
        bundlePath: String,
        detectionMethod: String? = nil,
        userGuidance: String? = nil
    ) {
        self.isTranslocated = isTranslocated
        self.bundlePath = bundlePath
        self.detectionMethod = detectionMethod
        self.userGuidance = userGuidance
    }
}

/// Detects macOS App Translocation (randomized `/private/var/folders/.../AppTranslocation/...` mounts)
/// and blocks mutating/launching operations that would break Wine runtime path resolution.
public enum AppTranslocation: Sendable {
    public static let guidanceMessage =
        "Move Open Window.app to /Applications and relaunch it. Running from a macOS App Translocation path breaks Wine runtime paths and is blocked for safety."

    private typealias SecTranslocateIsTranslocatedURLFn = @convention(c) (
        CFURL,
        UnsafeMutablePointer<Bool>,
        UnsafeMutablePointer<Unmanaged<CFError>?>?
    ) -> DarwinBoolean

    private static let securityFrameworkPath = "/System/Library/Frameworks/Security.framework/Security"

    /// Checks whether `bundleURL` is running from a macOS App Translocation path or security mount.
    public static func check(bundleURL: URL = Bundle.main.bundleURL) -> AppTranslocationStatus {
        let standardizedURL = bundleURL.standardizedFileURL
        let bundlePath = standardizedURL.path
        let resolvedPath = standardizedURL.resolvingSymlinksInPath().path

        if containsAppTranslocationSegment(bundlePath) || containsAppTranslocationSegment(resolvedPath) {
            return AppTranslocationStatus(
                isTranslocated: true,
                bundlePath: bundlePath,
                detectionMethod: "path",
                userGuidance: guidanceMessage
            )
        }

        if FileManager.default.fileExists(atPath: bundlePath),
           querySecurityFrameworkTranslocation(for: standardizedURL)
        {
            return AppTranslocationStatus(
                isTranslocated: true,
                bundlePath: bundlePath,
                detectionMethod: "SecTranslocateIsTranslocatedURL",
                userGuidance: guidanceMessage
            )
        }

        return AppTranslocationStatus(
            isTranslocated: false,
            bundlePath: bundlePath,
            detectionMethod: nil,
            userGuidance: nil
        )
    }

    /// Throws `OpenWindowError.appTranslocated` if `bundleURL` is translocated.
    public static func assertNotTranslocated(bundleURL: URL = Bundle.main.bundleURL) throws {
        let status = check(bundleURL: bundleURL)
        if status.isTranslocated {
            throw OpenWindowError.appTranslocated(bundlePath: status.bundlePath)
        }
    }

    // MARK: - Private Helpers

    private static func containsAppTranslocationSegment(_ path: String) -> Bool {
        if path.range(of: "/AppTranslocation/", options: [.caseInsensitive]) != nil {
            return true
        }
        return path.lowercased().hasSuffix("/apptranslocation")
    }

    private static func querySecurityFrameworkTranslocation(for url: URL) -> Bool {
        guard let handle = dlopen(securityFrameworkPath, RTLD_LAZY | RTLD_LOCAL) else {
            return false
        }
        defer { dlclose(handle) }

        guard let symbol = dlsym(handle, "SecTranslocateIsTranslocatedURL") else {
            return false
        }

        let fn = unsafeBitCast(symbol, to: SecTranslocateIsTranslocatedURLFn.self)
        var isTranslocated = false
        var errorRef: Unmanaged<CFError>?
        let succeeded = fn(url as CFURL, &isTranslocated, &errorRef)
        if let errorRef {
            _ = errorRef.takeRetainedValue()
        }

        return succeeded.boolValue && isTranslocated
    }
}
