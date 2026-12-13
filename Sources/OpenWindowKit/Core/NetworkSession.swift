import Foundation

/// The single `URLSession` OpenWindowKit uses for every download.
///
/// `URLSession.shared` persists a response cache in `~/Library/Caches/<bundle id or process name>/`
/// and cookie, HSTS and alt-svc state in `~/Library/HTTPStorages/<bundle id or process name>/`. Both are
/// outside the ARCHITECTURE.md §3 footprint. This session keeps all state in memory and writes nothing to
/// disk. Downloads are cached explicitly under `~/Library/Caches/OpenWindow/`.
public enum OpenWindowNetwork {
    public static let session = URLSession(configuration: makeConfiguration())

    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        return configuration
    }
}
