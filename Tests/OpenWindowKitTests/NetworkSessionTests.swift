import Foundation
import XCTest
@testable import OpenWindowKit

final class NetworkSessionTests: XCTestCase {
    func testSessionStoresNothingOnDisk() {
        for configuration in [OpenWindowNetwork.makeConfiguration(), OpenWindowNetwork.session.configuration] {
            XCTAssertNil(configuration.urlCache)
            XCTAssertNil(configuration.httpCookieStorage)
            XCTAssertNil(configuration.urlCredentialStorage)
            XCTAssertFalse(configuration.httpShouldSetCookies)
            XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
            XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        }
        XCTAssertFalse(OpenWindowNetwork.session === URLSession.shared)
    }

    func testDownloadersDefaultToTheEphemeralSession() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        XCTAssertTrue(Self.session(of: SteamManager(paths: paths)) === OpenWindowNetwork.session)
        XCTAssertTrue(Self.session(of: SteamHeaderCache(paths: paths)) === OpenWindowNetwork.session)
    }

    /// `URLSession.shared` writes `~/Library/Caches/<name>` and `~/Library/HTTPStorages/<name>`, outside
    /// the §3 footprint. Keep it out of the sources.
    func testSourcesNeverUseSharedURLSession() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        var scanned = 0
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                if code.contains("URLSession.shared") || code.contains("URLSession = .shared")
                    || code.contains("URLCache.shared") || code.contains("HTTPCookieStorage.shared") {
                    offenders.append("\(file.lastPathComponent):\(number + 1)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 10)
        XCTAssertEqual(offenders, [])
    }

    private static func session(of subject: Any) -> URLSession? {
        Mirror(reflecting: subject).children.first { $0.label == "session" }?.value as? URLSession
    }
}
