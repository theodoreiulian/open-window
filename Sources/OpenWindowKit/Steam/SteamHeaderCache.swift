import Foundation

/// Caches Steam store header artwork under `~/Library/Caches/OpenWindow/headers/`.
public actor SteamHeaderCache {
    private let paths: OpenWindowPaths
    private let session: URLSession

    public init(paths: OpenWindowPaths = .live, session: URLSession = OpenWindowNetwork.session) {
        self.paths = paths
        self.session = session
    }

    /// Returns the HTTPS Steam CDN URL for `appID`'s header artwork.
    public static func headerImageURL(for appID: Int) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "cdn.cloudflare.steamstatic.com"
        components.path = "/steam/apps/\(appID)/header.jpg"
        guard let url = components.url else {
            preconditionFailure("Unable to construct Steam header URL for appID \(appID)")
        }
        return url
    }

    /// Returns the local cached image URL if `appID` is already cached and non-empty.
    public func cachedImageURL(for appID: Int) throws -> URL? {
        let destination = try paths.headerImageFile(appID: appID)
        try paths.assertContainedInFootprint(destination)

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            return nil
        }

        if let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path),
           let size = attributes[.size] as? NSNumber,
           size.uint64Value > 0
        {
            return destination
        }

        return nil
    }

    /// Returns the cached header image URL for `appID`, downloading and caching it over HTTPS if needed.
    public func fetchHeaderImage(for appID: Int) async throws -> URL {
        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        let destination = try paths.headerImageFile(appID: appID)
        try paths.assertContainedInFootprint(destination)

        if let cached = try cachedImageURL(for: appID) {
            return cached
        }

        let remoteURL = Self.headerImageURL(for: appID)
        guard remoteURL.scheme?.lowercased() == "https" else {
            throw OpenWindowError.insecureURL(remoteURL.absoluteString)
        }

        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 30

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw OpenWindowError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw OpenWindowError.cancelled
        } catch {
            if Task.isCancelled {
                throw OpenWindowError.cancelled
            }
            throw OpenWindowError.downloadFailed(
                url: remoteURL.absoluteString,
                reason: error.localizedDescription
            )
        }

        if Task.isCancelled {
            throw OpenWindowError.cancelled
        }

        if let finalScheme = response.url?.scheme?.lowercased(), finalScheme != "https" {
            throw OpenWindowError.insecureURL(response.url?.absoluteString ?? remoteURL.absoluteString)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenWindowError.downloadFailed(
                url: remoteURL.absoluteString,
                reason: "Unexpected non-HTTP response"
            )
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw OpenWindowError.downloadFailed(
                url: remoteURL.absoluteString,
                reason: "HTTP status \(httpResponse.statusCode)"
            )
        }

        guard !data.isEmpty else {
            throw OpenWindowError.downloadFailed(
                url: remoteURL.absoluteString,
                reason: "Downloaded image payload was empty"
            )
        }

        let headersDir = destination.deletingLastPathComponent()
        try paths.ensureDirectoryExists(headersDir)
        try paths.assertContainedInFootprint(destination)

        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw OpenWindowError.ioError(
                operation: "write",
                path: destination.path,
                underlying: error.localizedDescription
            )
        }

        return destination
    }
}
