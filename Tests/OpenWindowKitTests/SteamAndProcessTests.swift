import CryptoKit
import Foundation
import XCTest
@testable import OpenWindowKit

final class SteamAndProcessTests: XCTestCase {
    // MARK: - PE Helpers

    private func makeSyntheticPE(
        isPE32Plus: Bool,
        totalSize: Int,
        winCertificateEntry: Data? = nil
    ) -> Data {
        let eLfanew = 0x80
        let coffSize = 20
        let optSize = isPE32Plus ? 240 : 224
        let minHeaderEnd = eLfanew + 4 + coffSize + optSize
        let actualSize = max(totalSize, minHeaderEnd + (winCertificateEntry?.count ?? 0))

        var data = Data(count: actualSize)
        func writeU16(_ value: UInt16, at offset: Int) {
            data[offset] = UInt8(value & 0xFF)
            data[offset + 1] = UInt8((value >> 8) & 0xFF)
        }
        func writeU32(_ value: UInt32, at offset: Int) {
            data[offset] = UInt8(value & 0xFF)
            data[offset + 1] = UInt8((value >> 8) & 0xFF)
            data[offset + 2] = UInt8((value >> 16) & 0xFF)
            data[offset + 3] = UInt8((value >> 24) & 0xFF)
        }

        // DOS Header ("MZ" + e_lfanew at 0x3C)
        data[0] = 0x4D
        data[1] = 0x5A
        writeU32(UInt32(eLfanew), at: 0x3C)

        // PE Signature ("PE\0\0")
        data[eLfanew] = 0x50
        data[eLfanew + 1] = 0x45
        data[eLfanew + 2] = 0x00
        data[eLfanew + 3] = 0x00

        // COFF SizeOfOptionalHeader (offset 4 + 16)
        writeU16(UInt16(optSize), at: eLfanew + 20)

        // Optional Header magic + NumberOfRvaAndSizes
        let optBase = eLfanew + 4 + coffSize
        writeU16(isPE32Plus ? 0x020B : 0x010B, at: optBase)
        let numRvaOffset = optBase + (isPE32Plus ? 108 : 92)
        let securityDirOffset = optBase + (isPE32Plus ? 112 : 96) + (4 * 8)
        writeU32(16, at: numRvaOffset)

        if let cert = winCertificateEntry {
            let certFileOffset = minHeaderEnd
            writeU32(UInt32(certFileOffset), at: securityDirOffset)
            writeU32(UInt32(cert.count), at: securityDirOffset + 4)
            data.replaceSubrange(certFileOffset..<(certFileOffset + cert.count), with: cert)
        }

        return data
    }

    private func makeWinCertificateTable(pkcs7Payload: Data) -> Data {
        let totalLength = UInt32(8 + pkcs7Payload.count)
        var table = Data()
        var lenLE = totalLength.littleEndian
        var revLE = UInt16(0x0200).littleEndian
        var typeLE = UInt16(0x0002).littleEndian // WIN_CERT_TYPE_PKCS_SIGNED_DATA
        table.append(Data(bytes: &lenLE, count: 4))
        table.append(Data(bytes: &revLE, count: 2))
        table.append(Data(bytes: &typeLE, count: 2))
        table.append(pkcs7Payload)
        return table
    }

    private func generatePKCS7SignedDataDER(commonName: String, in tempDir: URL) throws -> Data {
        let opensslURL = URL(fileURLWithPath: "/usr/bin/openssl")
        guard FileManager.default.isExecutableFile(atPath: opensslURL.path) else {
            throw XCTSkip("/usr/bin/openssl is not available")
        }

        let keyURL = tempDir.appendingPathComponent("key-\(UUID().uuidString).pem")
        let certURL = tempDir.appendingPathComponent("cert-\(UUID().uuidString).pem")
        let p7URL = tempDir.appendingPathComponent("p7-\(UUID().uuidString).der")

        func runOpenSSL(_ args: [String]) throws {
            let proc = Process()
            proc.executableURL = opensslURL
            proc.arguments = args
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0, "openssl failed for \(args)")
        }

        try runOpenSSL([
            "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
            "-nodes", "-keyout", keyURL.path, "-out", certURL.path,
            "-days", "1", "-subj", "/CN=\(commonName)"
        ])
        try runOpenSSL([
            "crl2pkcs7", "-nocrl", "-certfile", certURL.path,
            "-outform", "DER", "-out", p7URL.path
        ])
        return try Data(contentsOf: p7URL)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - PEVerifier Tests

    func testPEVerifierPE32PE32PlusSHA256RejectionsAndPKCS7Extraction() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)

        // Valid PE32 (0x010B) + SHA-256 verification.
        let pe32Data = makeSyntheticPE(isPE32Plus: false, totalSize: 4096)
        let pe32URL = home.appendingPathComponent("app32.exe")
        try pe32Data.write(to: pe32URL)
        let res32 = try PEVerifier.verify(fileAt: pe32URL, minimumSizeBytes: 1024)
        XCTAssertFalse(res32.isPE32Plus)
        XCTAssertFalse(res32.hasAuthenticodeTable)
        XCTAssertFalse(res32.isValveSigned)
        XCTAssertEqual(res32.fileSizeBytes, 4096)
        XCTAssertEqual(res32.sha256, Self.sha256Hex(pe32Data))

        // Res32 unsigned assertions.
        XCTAssertFalse(res32.isMicrosoftSigned)
        XCTAssertFalse(res32.isSigned(by: "microsoft"))
        XCTAssertFalse(res32.isSigned(by: ""))

        // Valid PE32+ (0x020B).
        let pe64Data = makeSyntheticPE(isPE32Plus: true, totalSize: 512 * 1024)
        let pe64URL = home.appendingPathComponent("app64.exe")
        try pe64Data.write(to: pe64URL)
        let res64 = try PEVerifier.verify(fileAt: pe64URL) // default minimum 512 KiB
        XCTAssertTrue(res64.isPE32Plus)
        XCTAssertEqual(res64.sha256, Self.sha256Hex(pe64Data))

        // Too-small rejection.
        XCTAssertThrowsError(try PEVerifier.verify(fileAt: pe32URL)) { error in
            guard case .installerVerificationFailed = error as? OpenWindowError else {
                return XCTFail("Expected installerVerificationFailed, got \(error)")
            }
        }

        // Corrupt headers: bad MZ, out-of-bounds e_lfanew, bad PE signature, bad optional magic.
        var badMZ = pe32Data
        badMZ[0] = 0x00
        let badMZURL = home.appendingPathComponent("badmz.exe")
        try badMZ.write(to: badMZURL)
        XCTAssertThrowsError(try PEVerifier.verify(fileAt: badMZURL, minimumSizeBytes: 64))

        var badLfanew = pe32Data
        badLfanew[0x3C] = 0xFF
        badLfanew[0x3D] = 0xFF
        let badLfanewURL = home.appendingPathComponent("badlfanew.exe")
        try badLfanew.write(to: badLfanewURL)
        XCTAssertThrowsError(try PEVerifier.verify(fileAt: badLfanewURL, minimumSizeBytes: 64))

        var badPESig = pe32Data
        badPESig[0x80] = 0x00
        let badPEURL = home.appendingPathComponent("badpe.exe")
        try badPESig.write(to: badPEURL)
        XCTAssertThrowsError(try PEVerifier.verify(fileAt: badPEURL, minimumSizeBytes: 64))

        var badOptMagic = pe32Data
        badOptMagic[0x80 + 24] = 0x99
        let badMagicURL = home.appendingPathComponent("badmagic.exe")
        try badOptMagic.write(to: badMagicURL)
        XCTAssertThrowsError(try PEVerifier.verify(fileAt: badMagicURL, minimumSizeBytes: 64))

        // ASN.1 DER PKCS#7 certificate extraction (Valve vs non-Valve).
        let valvePKCS7 = try generatePKCS7SignedDataDER(commonName: "Valve Corp.", in: home)
        let valveTable = makeWinCertificateTable(pkcs7Payload: valvePKCS7)
        let signedValvePE = makeSyntheticPE(isPE32Plus: false, totalSize: 4096, winCertificateEntry: valveTable)
        let signedValveURL = home.appendingPathComponent("SteamSetup-valve.exe")
        try signedValvePE.write(to: signedValveURL)

        let valveResult = try PEVerifier.verify(fileAt: signedValveURL, minimumSizeBytes: 1024)
        XCTAssertTrue(valveResult.hasAuthenticodeTable)
        XCTAssertEqual(valveResult.signerSubjects, ["Valve Corp."])
        XCTAssertTrue(valveResult.isValveSigned)
        XCTAssertFalse(valveResult.isMicrosoftSigned)
        XCTAssertTrue(valveResult.isSigned(by: "VALVE"))

        let msPKCS7 = try generatePKCS7SignedDataDER(commonName: "Microsoft Corporation", in: home)
        let msTable = makeWinCertificateTable(pkcs7Payload: msPKCS7)
        let signedMSPE = makeSyntheticPE(isPE32Plus: true, totalSize: 4096, winCertificateEntry: msTable)
        let signedMSURL = home.appendingPathComponent("vc_redist.x64.exe")
        try signedMSPE.write(to: signedMSURL)

        let msResult = try PEVerifier.verify(fileAt: signedMSURL, minimumSizeBytes: 1024)
        XCTAssertTrue(msResult.hasAuthenticodeTable)
        XCTAssertEqual(msResult.signerSubjects, ["Microsoft Corporation"])
        XCTAssertTrue(msResult.isMicrosoftSigned)
        XCTAssertTrue(msResult.isSigned(by: "MICROSOFT"))
        XCTAssertTrue(msResult.isSigned(by: "corporation"))
        XCTAssertFalse(msResult.isSigned(by: ""))
        XCTAssertFalse(msResult.isSigned(by: "valve"))
        XCTAssertFalse(msResult.isValveSigned)

        let otherPKCS7 = try generatePKCS7SignedDataDER(commonName: "Other Publisher LLC", in: home)
        let otherTable = makeWinCertificateTable(pkcs7Payload: otherPKCS7)
        let signedOtherPE = makeSyntheticPE(isPE32Plus: false, totalSize: 4096, winCertificateEntry: otherTable)
        let signedOtherURL = home.appendingPathComponent("SteamSetup-other.exe")
        try signedOtherPE.write(to: signedOtherURL)

        let otherResult = try PEVerifier.verify(fileAt: signedOtherURL, minimumSizeBytes: 1024)
        XCTAssertTrue(otherResult.hasAuthenticodeTable)
        XCTAssertEqual(otherResult.signerSubjects, ["Other Publisher LLC"])
        XCTAssertFalse(otherResult.isValveSigned)
        XCTAssertFalse(otherResult.isMicrosoftSigned)

        // Corrupt PKCS#7 table throws installerVerificationFailed.
        let badCertTable = makeWinCertificateTable(pkcs7Payload: Data([0x30, 0x03, 0x02, 0x01, 0x00]))
        let badCertPE = makeSyntheticPE(isPE32Plus: false, totalSize: 4096, winCertificateEntry: badCertTable)
        let badCertURL = home.appendingPathComponent("bad-pkcs7.exe")
        try badCertPE.write(to: badCertURL)
        XCTAssertThrowsError(try PEVerifier.verify(fileAt: badCertURL, minimumSizeBytes: 1024)) { error in
            guard case .installerVerificationFailed = error as? OpenWindowError else {
                return XCTFail("Expected installerVerificationFailed, got \(error)")
            }
        }
    }

    // MARK: - SteamManager Installed Games & Install Tests

    func testSteamInstalledGamesMultiLibraryAndDriveCSafety() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let fm = FileManager.default
        let bottleDir = try paths.bottleDirectory(named: "steam")
        let driveC = try paths.bottleDriveC(named: "steam")
        let primarySteam = driveC.appendingPathComponent("Program Files (x86)/Steam", isDirectory: true)
        let primaryApps = primarySteam.appendingPathComponent("steamapps", isDirectory: true)
        let secondLibApps = driveC.appendingPathComponent("Games/SteamLibrary/steamapps", isDirectory: true)

        try paths.ensureDirectoryExists(bottleDir)
        try paths.ensureDirectoryExists(primaryApps.appendingPathComponent("common/dota 2 beta", isDirectory: true))
        try paths.ensureDirectoryExists(secondLibApps.appendingPathComponent("common/Half-Life 2", isDirectory: true))

        // Multi-library libraryfolders.vdf with C:\ drives + ignored non-C drives (D:\, Z:\).
        let libraryFoldersVDF = """
        "libraryfolders"
        {
            "0"
            {
                "path"      "C:\\\\Program Files (x86)\\\\Steam"
                "apps"
                {
                    "570"   "54231234567"
                }
            }
            "1"
            {
                "path"      "C:\\\\Games\\\\SteamLibrary"
                "apps"
                {
                    "220"   "9876543210"
                }
            }
            "2"
            {
                "path"      "D:\\\\ExternalSteam"
            }
            "3"
            {
                "path"      "Z:\\\\Users\\\\evil"
            }
        }
        """
        try Data(libraryFoldersVDF.utf8).write(to: primaryApps.appendingPathComponent("libraryfolders.vdf"))

        let dotaACF = """
        "AppState"
        {
            "appid"         "570"
            "name"          "Dota 2"
            "StateFlags"    "4"
            "installdir"    "dota 2 beta"
            "SizeOnDisk"    "54231234567"
        }
        """
        let hl2ACF = """
        "AppState"
        {
            "appid"         "220"
            "name"          "Half-Life 2"
            "StateFlags"    "4"
            "installdir"    "Half-Life 2"
            "SizeOnDisk"    "9876543210"
        }
        """
        try Data(dotaACF.utf8).write(to: primaryApps.appendingPathComponent("appmanifest_570.acf"))
        try Data(hl2ACF.utf8).write(to: secondLibApps.appendingPathComponent("appmanifest_220.acf"))
        XCTAssertTrue(fm.fileExists(atPath: primaryApps.appendingPathComponent("appmanifest_570.acf").path))

        let steamManager = SteamManager(paths: paths)
        let games = try steamManager.installedGames(inBottle: "steam")
        XCTAssertEqual(games.map(\.appID), [570, 220])
        XCTAssertEqual(games.map(\.name), ["Dota 2", "Half-Life 2"])
        XCTAssertEqual(games[0].sizeOnDisk, 54_231_234_567)
        XCTAssertEqual(games[0].stateFlags, 4)
        XCTAssertEqual(games[0].hostInstallURL?.lastPathComponent, "dota 2 beta")
        XCTAssertEqual(games[1].libraryPath, "C:\\Games\\SteamLibrary")
        XCTAssertEqual(games[1].hostInstallURL?.lastPathComponent, "Half-Life 2")
        XCTAssertTrue(paths.isContained(try XCTUnwrap(games[0].hostInstallURL), within: driveC))
        XCTAssertTrue(paths.isContained(try XCTUnwrap(games[1].hostInstallURL), within: driveC))
    }

    func testSteamManagerDefaultAndPrerequisiteURLs() {
        XCTAssertEqual(
            SteamManager.defaultInstallerURL.absoluteString,
            "https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe"
        )
        XCTAssertEqual(SteamManager.vcRedistX86URL.scheme?.lowercased(), "https")
        XCTAssertEqual(SteamManager.vcRedistX86URL.host?.lowercased(), "aka.ms")
        XCTAssertEqual(
            SteamManager.vcRedistX86URL.absoluteString,
            "https://aka.ms/vs/17/release/vc_redist.x86.exe"
        )
        XCTAssertEqual(SteamManager.vcRedistX64URL.scheme?.lowercased(), "https")
        XCTAssertEqual(SteamManager.vcRedistX64URL.host?.lowercased(), "aka.ms")
        XCTAssertEqual(
            SteamManager.vcRedistX64URL.absoluteString,
            "https://aka.ms/vs/17/release/vc_redist.x64.exe"
        )
        XCTAssertEqual(SteamPrerequisiteURLs.default.vcRedistX86, SteamManager.vcRedistX86URL)
        XCTAssertEqual(SteamPrerequisiteURLs.default.vcRedistX64, SteamManager.vcRedistX64URL)
    }

    func testSteamInstallRejectsInsecureURLsBadSignersAndMissingSteamExecutable() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let bottleManager = BottleManager(paths: paths)

        // Probe script exits 0 for SteamSetup.exe WITHOUT creating steam.exe (and exits 1 if requested via marker).
        let failPrereqFlag = home.appendingPathComponent("fail_prereq.flag")
        let wineScript = """
        #!/bin/sh
        if [ "$1" = "wineboot" ]; then
          exit 0
        fi
        case "$1" in
          *vc_redist.x86.exe)
            if [ -f "\(failPrereqFlag.path)" ]; then
              exit 1
            fi
            exit 0
            ;;
        esac
        exit 0
        """
        let runtime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("rt"),
            wineScriptBody: wineScript
        )

        _ = try await bottleManager.create(name: "steam", runtime: runtime)

        let session = MockURLProtocol.makeSession()
        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager, session: session)

        XCTAssertEqual(Int32(3010 & 0xFF), 194)
        XCTAssertEqual(Int32(1638 & 0xFF), 102)

        // 1. Non-HTTPS SteamSetup URL rejected.
        let insecureURL = try XCTUnwrap(URL(string: "http://example.com/SteamSetup.exe"))
        do {
            _ = try await steamManager.install(
                inBottle: "steam",
                runtime: runtime,
                installerURL: insecureURL,
                installPrerequisites: false
            )
            XCTFail("Expected insecureURL error")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .insecureURL("http://example.com/SteamSetup.exe"))
        }

        // 2. Non-HTTPS prerequisite URLs rejected.
        let validDummyHTTPS = try XCTUnwrap(URL(string: "https://mock.openwindow.test/unused/SteamSetup.exe"))
        let insecureX86 = try XCTUnwrap(URL(string: "http://example.com/vc_redist.x86.exe"))
        do {
            _ = try await steamManager.install(
                inBottle: "steam",
                runtime: runtime,
                installerURL: validDummyHTTPS,
                installPrerequisites: true,
                prerequisiteURLs: SteamPrerequisiteURLs(vcRedistX86: insecureX86, vcRedistX64: SteamManager.vcRedistX64URL)
            )
            XCTFail("Expected insecureURL for vcRedistX86")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .insecureURL("http://example.com/vc_redist.x86.exe"))
        }

        let insecureX64 = try XCTUnwrap(URL(string: "http://example.com/vc_redist.x64.exe"))
        do {
            _ = try await steamManager.install(
                inBottle: "steam",
                runtime: runtime,
                installerURL: validDummyHTTPS,
                installPrerequisites: true,
                prerequisiteURLs: SteamPrerequisiteURLs(vcRedistX86: SteamManager.vcRedistX86URL, vcRedistX64: insecureX64)
            )
            XCTFail("Expected insecureURL for vcRedistX64")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .insecureURL("http://example.com/vc_redist.x64.exe"))
        }

        // 3. Non-Microsoft Authenticode signature on prerequisite rejected.
        let otherPKCS7 = try generatePKCS7SignedDataDER(commonName: "Untrusted Vendor", in: home)
        let otherPE = makeSyntheticPE(
            isPE32Plus: false,
            totalSize: 2048,
            winCertificateEntry: makeWinCertificateTable(pkcs7Payload: otherPKCS7)
        )
        let badPrereqURL = try XCTUnwrap(URL(string: "https://mock.openwindow.test/bad-prereq/vc_redist.x86.exe"))
        MockURLProtocol.register(url: badPrereqURL) { request in
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(otherPE.count)"]
            ))
            return (response, otherPE)
        }
        defer { MockURLProtocol.unregister(url: badPrereqURL) }

        do {
            _ = try await steamManager.install(
                inBottle: "steam",
                runtime: runtime,
                installerURL: validDummyHTTPS,
                minimumInstallerSize: 1024,
                installPrerequisites: true,
                prerequisiteURLs: SteamPrerequisiteURLs(vcRedistX86: badPrereqURL, vcRedistX64: SteamManager.vcRedistX64URL)
            )
            XCTFail("Expected installerVerificationFailed for non-Microsoft VC++ signer")
        } catch let error as OpenWindowError {
            guard case .installerVerificationFailed = error else {
                return XCTFail("Expected installerVerificationFailed, got \(error)")
            }
        }

        // 4. Prerequisite non-0/3010/1638 exit code throws processExitedWithError and cleans up staged file.
        let msPKCS7 = try generatePKCS7SignedDataDER(commonName: "Microsoft Corporation", in: home)
        let msPE = makeSyntheticPE(
            isPE32Plus: false,
            totalSize: 2048,
            winCertificateEntry: makeWinCertificateTable(pkcs7Payload: msPKCS7)
        )
        let goodX86URL = try XCTUnwrap(URL(string: "https://mock.openwindow.test/fail-exit/vc_redist.x86.exe"))
        MockURLProtocol.register(url: goodX86URL) { request in
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(msPE.count)"]
            ))
            return (response, msPE)
        }
        defer { MockURLProtocol.unregister(url: goodX86URL) }

        try Data("1".utf8).write(to: failPrereqFlag)
        do {
            _ = try await steamManager.install(
                inBottle: "steam",
                runtime: runtime,
                installerURL: validDummyHTTPS,
                minimumInstallerSize: 1024,
                installPrerequisites: true,
                prerequisiteURLs: SteamPrerequisiteURLs(vcRedistX86: goodX86URL, vcRedistX64: SteamManager.vcRedistX64URL)
            )
            XCTFail("Expected processExitedWithError for exit code 1")
        } catch let error as OpenWindowError {
            guard case let .processExitedWithError(_, code, _) = error else {
                return XCTFail("Expected processExitedWithError, got \(error)")
            }
            XCTAssertEqual(code, 1)
        }
        try? FileManager.default.removeItem(at: failPrereqFlag)

        let userTempDir = try paths.bottleUserTempDirectory(named: "steam", user: BottleConfig.defaultWindowsUser)
        XCTAssertFalse(FileManager.default.fileExists(atPath: userTempDir.appendingPathComponent("vc_redist.x86.exe").path))

        // 5. Non-Valve Authenticode signature on SteamSetup.exe rejected.
        let badSignerURL = try XCTUnwrap(URL(string: "https://mock.openwindow.test/bad-signer/SteamSetup.exe"))
        MockURLProtocol.register(url: badSignerURL) { request in
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(otherPE.count)"]
            ))
            return (response, otherPE)
        }
        defer { MockURLProtocol.unregister(url: badSignerURL) }

        do {
            _ = try await steamManager.install(
                inBottle: "steam",
                runtime: runtime,
                installerURL: badSignerURL,
                minimumInstallerSize: 1024,
                installPrerequisites: false
            )
            XCTFail("Expected installerVerificationFailed for non-Valve Authenticode signer")
        } catch let error as OpenWindowError {
            guard case .installerVerificationFailed = error else {
                return XCTFail("Expected installerVerificationFailed, got \(error)")
            }
        }

        // 6. SteamSetup.exe exits 0 WITHOUT creating steam.exe -> throws installerVerificationFailed and cleans up temp copy.
        let valvePKCS7 = try generatePKCS7SignedDataDER(commonName: "Valve Corp.", in: home)
        let valvePE = makeSyntheticPE(
            isPE32Plus: false,
            totalSize: 4096,
            winCertificateEntry: makeWinCertificateTable(pkcs7Payload: valvePKCS7)
        )
        let noExeURL = try XCTUnwrap(URL(string: "https://mock.openwindow.test/no-steam-exe/SteamSetup.exe"))
        MockURLProtocol.register(url: noExeURL) { request in
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(valvePE.count)"]
            ))
            return (response, valvePE)
        }
        defer { MockURLProtocol.unregister(url: noExeURL) }

        do {
            _ = try await steamManager.install(
                inBottle: "steam",
                runtime: runtime,
                installerURL: noExeURL,
                minimumInstallerSize: 1024,
                installPrerequisites: false
            )
            XCTFail("Expected installerVerificationFailed when steam.exe is missing after install")
        } catch let error as OpenWindowError {
            guard case let .installerVerificationFailed(reason) = error else {
                return XCTFail("Expected installerVerificationFailed, got \(error)")
            }
            XCTAssertTrue(reason.contains("steam.exe"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: userTempDir.appendingPathComponent("SteamSetup.exe").path))
    }

    func testSteamFullInstallEnforcesMsyncKillsWineserverInstallsVCRedistsAndSteam() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let bottleManager = BottleManager(paths: paths)
        let eventsLogURL = home.appendingPathComponent("install_events.log")
        let detailsLogURL = home.appendingPathComponent("install_details.log")
        let userTempDir = try paths.bottleUserTempDirectory(named: "steam", user: BottleConfig.defaultWindowsUser)
        let sanitizedUser = userTempDir.deletingLastPathComponent().lastPathComponent

        let wineserverScript = """
        #!/bin/sh
        printf 'wineserver|%s|%s|msync=%s\\n' "$1" "$WINEPREFIX" "${WINEMSYNC:-UNSET}" >> "\(eventsLogURL.path)"
        exit 0
        """

        let wineScript = """
        #!/bin/sh
        if [ "$1" = "wineboot" ]; then
          exit 0
        fi
        printf 'wine|%s\\n' "$*" >> "\(eventsLogURL.path)"

        compat_val="${OW_COMPATDB:-UNSET}"
        backend_val="${OW_GRAPHICS_BACKEND:-UNSET}"
        yz_absent="NO"
        if [ ! -e "$WINEPREFIX/dosdevices/y:" ] && [ ! -e "$WINEPREFIX/dosdevices/z:" ]; then
          yz_absent="YES"
        fi

        # POSIX 8-bit WEXITSTATUS masks Windows 3010 -> 194 and 1638 -> 102.
        case "$1" in
          *vc_redist.x86.exe)
            staged="NO"
            if [ -f "\(userTempDir.path)/vc_redist.x86.exe" ]; then staged="YES"; fi
            printf 'x86|msync=%s|backend=%s|compat=%s|yz_absent=%s|staged=%s\\n' "$WINEMSYNC" "$backend_val" "$compat_val" "$yz_absent" "$staged" >> "\(detailsLogURL.path)"
            exit 194
            ;;
          *vc_redist.x64.exe)
            staged="NO"
            if [ -f "\(userTempDir.path)/vc_redist.x64.exe" ]; then staged="YES"; fi
            printf 'x64|msync=%s|backend=%s|compat=%s|yz_absent=%s|staged=%s\\n' "$WINEMSYNC" "$backend_val" "$compat_val" "$yz_absent" "$staged" >> "\(detailsLogURL.path)"
            exit 102
            ;;
          *SteamSetup.exe)
            staged="NO"
            if [ -f "\(userTempDir.path)/SteamSetup.exe" ]; then staged="YES"; fi
            printf 'steam|msync=%s|backend=%s|compat=%s|yz_absent=%s|staged=%s|pipe_ignore=%s\\n' "$WINEMSYNC" "$backend_val" "$compat_val" "$yz_absent" "$staged" "$WINE_WAIT_CHILD_PIPE_IGNORE" >> "\(detailsLogURL.path)"
            mkdir -p "$WINEPREFIX/drive_c/Program Files (x86)/Steam"
            printf 'MZ' > "$WINEPREFIX/drive_c/Program Files (x86)/Steam/steam.exe"
            exit 0
            ;;
        esac
        exit 1
        """

        let runtime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("rt"),
            wineScriptBody: wineScript,
            wineserverScriptBody: wineserverScript
        )

        // Start with msync: false to prove install enforces msync = true before restarting wineserver.
        let created = try await bottleManager.create(
            name: "steam",
            runtime: runtime,
            initialConfig: BottleConfig(name: "steam", msync: false)
        )
        XCTAssertFalse(created.msync)

        // Clear any files created during bottle setup so install assertions reflect only install().
        try? FileManager.default.removeItem(at: eventsLogURL)
        try? FileManager.default.removeItem(at: detailsLogURL)
        try? FileManager.default.removeItem(at: paths.mergedCompatDBFile(bottle: "steam"))

        let msPKCS7 = try generatePKCS7SignedDataDER(commonName: "Microsoft Corporation", in: home)
        let vcX86Installer = makeSyntheticPE(
            isPE32Plus: false,
            totalSize: 2048,
            winCertificateEntry: makeWinCertificateTable(pkcs7Payload: msPKCS7)
        )
        let vcX64Installer = makeSyntheticPE(
            isPE32Plus: true,
            totalSize: 2560,
            winCertificateEntry: makeWinCertificateTable(pkcs7Payload: msPKCS7)
        )
        let valvePKCS7 = try generatePKCS7SignedDataDER(commonName: "Valve Corp.", in: home)
        let valveInstaller = makeSyntheticPE(
            isPE32Plus: false,
            totalSize: 4096,
            winCertificateEntry: makeWinCertificateTable(pkcs7Payload: valvePKCS7)
        )

        let x86URL = try XCTUnwrap(URL(string: "https://mock.openwindow.test/full/vc_redist.x86.exe"))
        let x64URL = try XCTUnwrap(URL(string: "https://mock.openwindow.test/full/vc_redist.x64.exe"))
        let steamURL = try XCTUnwrap(URL(string: "https://mock.openwindow.test/full/SteamSetup.exe"))

        for (url, payload) in [(x86URL, vcX86Installer), (x64URL, vcX64Installer), (steamURL, valveInstaller)] {
            MockURLProtocol.register(url: url) { request in
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(payload.count)"]
                ))
                return (response, payload)
            }
        }
        defer {
            MockURLProtocol.unregister(url: x86URL)
            MockURLProtocol.unregister(url: x64URL)
            MockURLProtocol.unregister(url: steamURL)
        }

        final class PhaseCollector: @unchecked Sendable {
            private let lock = NSLock()
            var phases: [SteamInstallProgress.Phase] = []
            func append(_ phase: SteamInstallProgress.Phase) {
                lock.lock()
                phases.append(phase)
                lock.unlock()
            }
        }
        let collector = PhaseCollector()

        let session = MockURLProtocol.makeSession()
        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager, session: session)

        XCTAssertEqual(Int32(3010 & 0xFF), 194)
        XCTAssertEqual(Int32(1638 & 0xFF), 102)

        let verification = try await steamManager.install(
            inBottle: "steam",
            runtime: runtime,
            installerURL: steamURL,
            minimumInstallerSize: 1024,
            progress: { update in
                collector.append(update.phase)
            },
            installPrerequisites: true,
            prerequisiteURLs: SteamPrerequisiteURLs(vcRedistX86: x86URL, vcRedistX64: x64URL)
        )

        XCTAssertTrue(verification.isValveSigned)
        XCTAssertEqual(verification.sha256, Self.sha256Hex(valveInstaller))
        XCTAssertTrue(collector.phases.contains(.downloading))
        XCTAssertTrue(collector.phases.contains(.verifying))
        XCTAssertTrue(collector.phases.contains(.installing))
        XCTAssertEqual(collector.phases.last, .finished)

        // msync=true was persisted on bottle config.
        XCTAssertTrue(try bottleManager.load(named: "steam").msync)
        XCTAssertTrue(try steamManager.isSteamInstalled(inBottle: "steam"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try paths.mergedCompatDBFile(bottle: "steam").path))

        // Chronological execution order: wineserver -k -> wineserver -w -> vc_redist.x86 -> vc_redist.x64 -> SteamSetup.exe.
        let bottleDir = try paths.bottleDirectory(named: "steam")
        let events = try String(contentsOf: eventsLogURL, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(events, [
            "wineserver|-k|\(bottleDir.path)|msync=1",
            "wineserver|-w|\(bottleDir.path)|msync=1",
            "wine|C:\\users\\\(sanitizedUser)\\Temp\\vc_redist.x86.exe /install /quiet /norestart",
            "wine|C:\\users\\\(sanitizedUser)\\Temp\\vc_redist.x64.exe /install /quiet /norestart",
            "wine|C:\\users\\\(sanitizedUser)\\Temp\\SteamSetup.exe /S"
        ])

        let details = try String(contentsOf: detailsLogURL, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(details, [
            "x86|msync=1|backend=wined3d|compat=UNSET|yz_absent=YES|staged=YES",
            "x64|msync=1|backend=wined3d|compat=UNSET|yz_absent=YES|staged=YES",
            "steam|msync=1|backend=wined3d|compat=UNSET|yz_absent=YES|staged=YES|pipe_ignore=steam.exe"
        ])

        // All staged temp copies inside drive_c/users/<user>/Temp/ were removed in defer; downloads remain cached.
        for stagedName in ["vc_redist.x86.exe", "vc_redist.x64.exe", "SteamSetup.exe"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: userTempDir.appendingPathComponent(stagedName).path))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.vcRedistX86File.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.vcRedistX64File.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.steamInstallerFile.path))
    }

    // MARK: - SteamHeaderCache Tests

    func testSteamHeaderCacheDownloadsCachesAndServesFromCachesHeadersDir() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let session = MockURLProtocol.makeSession()
        let cache = SteamHeaderCache(paths: paths, session: session)

        let appID = 570
        let remoteURL = SteamHeaderCache.headerImageURL(for: appID)
        let expectedLocalFile = try paths.headerImageFile(appID: appID)
        XCTAssertTrue(paths.isContained(expectedLocalFile, within: paths.headerImageCacheDirectory))
        let initialCached = try await cache.cachedImageURL(for: appID)
        XCTAssertNil(initialCached)

        final class HitCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func increment() {
                lock.lock()
                count += 1
                lock.unlock()
            }
        }
        let hits = HitCounter()
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

        MockURLProtocol.register(url: remoteURL) { request in
            hits.increment()
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/jpeg"]
            ))
            return (response, fakeJPEG)
        }
        defer { MockURLProtocol.unregister(url: remoteURL) }

        let fetchedURL = try await cache.fetchHeaderImage(for: appID)
        XCTAssertEqual(fetchedURL, expectedLocalFile)
        XCTAssertEqual(try Data(contentsOf: fetchedURL), fakeJPEG)
        XCTAssertEqual(hits.count, 1)

        // Second fetch must hit the local cache without hitting URLProtocol again.
        let cachedURL = try await cache.fetchHeaderImage(for: appID)
        XCTAssertEqual(cachedURL, expectedLocalFile)
        XCTAssertEqual(hits.count, 1)
    }

    // MARK: - WineProcessManager & SizeCappedLogWriter Tests

    func testSizeCappedLogWriterRotationAndFootprintEnforcement() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)

        // Rejects log file outside footprint.
        let outsideLog = home.appendingPathComponent("outside.log")
        XCTAssertThrowsError(try SizeCappedLogWriter(logFileURL: outsideLog, paths: paths, maxBytes: 100)) { error in
            guard case .pathOutsideFootprint = error as? OpenWindowError else {
                return XCTFail("Expected pathOutsideFootprint, got \(error)")
            }
        }

        let logURL = try paths.bottleLogFile(named: "rot-test", label: "wine")
        let writer = try SizeCappedLogWriter(logFileURL: logURL, paths: paths, maxBytes: 20)
        writer.write("123456789012345") // 15 bytes
        writer.write("ABCDEFGHIJKLMNO") // exceeds 20 -> rotates to .log.1
        writer.close()

        let rotatedURL = URL(fileURLWithPath: logURL.path + ".1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotatedURL.path))
        XCTAssertEqual(try String(contentsOf: rotatedURL, encoding: .utf8), "123456789012345")
        XCTAssertEqual(try String(contentsOf: logURL, encoding: .utf8), "ABCDEFGHIJKLMNO")
    }

    func testWineProcessManagerTrackingKillWithWineserverCancellationAndReadLogs() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let markerURL = home.appendingPathComponent("wineserver_kill_marker.txt")

        let serverScript = """
        #!/bin/sh
        printf '%s|%s|msync=%s\\n' "$1" "$WINEPREFIX" "${WINEMSYNC:-UNSET}" >> "\(markerURL.path)"
        exit 0
        """
        let sleepRuntime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("sleep-rt"),
            targetCommand: "/bin/sleep",
            wineserverScriptBody: serverScript
        )

        let processMgr = WineProcessManager(paths: paths)
        let bottle = BottleConfig(name: "sleeper")
        let bottleDir = try paths.bottleDirectory(named: "sleeper")
        try paths.ensureDirectoryExists(bottleDir)

        // 1. Launch + PID tracking + isRunning + kill(bottle:) executes `wineserver -k` then `wineserver -w`.
        let tracked = try await processMgr.launch(
            bottle: bottle,
            runtime: sleepRuntime,
            executable: "30",
            environment: ["PATH": "/bin:/usr/bin"],
            logLabel: "sleep"
        )
        XCTAssertGreaterThan(tracked.pid, 0)
        let runningNow = await processMgr.isRunning(bottle: "sleeper")
        let pidsNow = await processMgr.runningPIDs(bottle: "sleeper")
        XCTAssertTrue(runningNow)
        XCTAssertEqual(pidsNow, [tracked.pid])
        XCTAssertTrue(FileManager.default.fileExists(atPath: try paths.bottlePIDsFile(named: "sleeper").path))

        try await processMgr.kill(bottle: "sleeper", runtime: sleepRuntime, timeout: .milliseconds(250))

        let runningAfterKill = await processMgr.isRunning(bottle: "sleeper")
        XCTAssertFalse(runningAfterKill)
        let pidsAfterKill = await processMgr.runningPIDs(bottle: "sleeper")
        XCTAssertTrue(pidsAfterKill.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try paths.bottlePIDsFile(named: "sleeper").path))

        let markerLines = try String(contentsOf: markerURL, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(markerLines, [
            "-k|\(bottleDir.path)|msync=1",
            "-w|\(bottleDir.path)|msync=1"
        ])

        // Verify kill respects msync: false in bottle.json when invoking wineserver -k and -w.
        try Data("{\"msync\":false}".utf8).write(to: try paths.bottleConfigFile(named: "sleeper"))
        try? FileManager.default.removeItem(at: markerURL)
        try await processMgr.kill(bottle: "sleeper", runtime: sleepRuntime, timeout: .milliseconds(250))
        let noMsyncLines = try String(contentsOf: markerURL, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(noMsyncLines, [
            "-k|\(bottleDir.path)|msync=0",
            "-w|\(bottleDir.path)|msync=0"
        ])

        // 2. Task cancellation on runAndWait terminates child cleanly.
        let task = Task {
            try await processMgr.runAndWait(
                bottle: bottle,
                runtime: sleepRuntime,
                executable: "30",
                environment: ["PATH": "/bin:/usr/bin"],
                logLabel: "cancel-sleep"
            )
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch let error as OpenWindowError {
            XCTAssertEqual(error, .cancelled)
        }
        let runningAfterCancel = await processMgr.isRunning(bottle: "sleeper")
        XCTAssertFalse(runningAfterCancel)

        // 3. readLogs multi-file headers and maxLines trailing slicing.
        let wineLog = try paths.bottleLogFile(named: "sleeper", label: "wine")
        let steamLog = try paths.bottleLogFile(named: "sleeper", label: "steam")
        try paths.ensureDirectoryExists(wineLog.deletingLastPathComponent())
        try Data("w1\nw2\nw3\n".utf8).write(to: wineLog)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10)], ofItemAtPath: wineLog.path)
        try Data("s1\ns2\ns3\ns4\n".utf8).write(to: steamLog)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: steamLog.path)

        let fullLogs = try await processMgr.readLogs(bottle: "sleeper", maxLines: 50)
        XCTAssertTrue(fullLogs.contains("==> wine.log <=="))
        XCTAssertTrue(fullLogs.contains("==> steam.log <=="))
        XCTAssertTrue(fullLogs.contains("w1"))
        XCTAssertTrue(fullLogs.contains("s4"))

        let tailed = try await processMgr.readLogs(bottle: "sleeper", maxLines: 2)
        XCTAssertEqual(tailed, "s3\ns4")
        let emptyMaxZero = try await processMgr.readLogs(bottle: "sleeper", maxLines: 0)
        XCTAssertEqual(emptyMaxZero, "")
        let missingBottleLogs = try await processMgr.readLogs(bottle: "no-logs-yet", maxLines: 50)
        XCTAssertEqual(missingBottleLogs, "")
    }

    func testWineProcessManagerCapturesStderrIntoBottleLogAndReadLogs() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)

        let stderrScript = """
        #!/bin/sh
        printf 'stderr-only-line-1\\n' >&2
        printf 'stderr-only-password=errSecret99\\n' >&2
        printf 'stderr-only-line-2-no-newline' >&2
        exit 0
        """
        let runtime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("stderr-rt"),
            wineScriptBody: stderrScript
        )

        let processMgr = WineProcessManager(paths: paths)
        let bottle = BottleConfig(name: "stderr-bottle")
        try paths.ensureDirectoryExists(try paths.bottleDirectory(named: "stderr-bottle"))

        let result = try await processMgr.runAndWait(
            bottle: bottle,
            runtime: runtime,
            executable: "err.exe",
            environment: ["PATH": "/bin:/usr/bin"],
            logLabel: "stderr-run"
        )
        XCTAssertEqual(result.terminationStatus, 0)

        let expectedRunLog = try paths.bottleLogFile(named: "stderr-bottle", label: "stderr-run")
        XCTAssertEqual(result.logFileURL, expectedRunLog)
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedRunLog.path))

        let diskRunLog = try String(contentsOf: expectedRunLog, encoding: .utf8)
        XCTAssertTrue(diskRunLog.contains("stderr-only-line-1"))
        XCTAssertTrue(diskRunLog.contains("stderr-only-password=[REDACTED]"))
        XCTAssertFalse(diskRunLog.contains("errSecret99"))
        XCTAssertTrue(diskRunLog.contains("stderr-only-line-2-no-newline"))

        let readRunLogs = try await processMgr.readLogs(bottle: "stderr-bottle", maxLines: 50)
        XCTAssertTrue(readRunLogs.contains("stderr-only-line-1"))
        XCTAssertTrue(readRunLogs.contains("stderr-only-password=[REDACTED]"))
        XCTAssertFalse(readRunLogs.contains("errSecret99"))
        XCTAssertTrue(readRunLogs.contains("stderr-only-line-2-no-newline"))

        // Also verify detached launch() captures BOTH stdout and stderr directly to Logs/OpenWindow/<bottle>/<label>.log
        // even after launch() returns, and rotates oversized existing logs.
        let delayedDetachedScript = """
        #!/bin/sh
        sleep 0.08
        printf 'stdout-after-launch\\n'
        printf 'stderr-only-line-1\\n' >&2
        printf 'stderr-only-password=errSecret99\\n' >&2
        printf 'stderr-only-line-2-no-newline' >&2
        exit 0
        """
        let delayedRuntime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("delayed-stderr-rt"),
            wineScriptBody: delayedDetachedScript
        )

        let expectedLaunchLog = try paths.bottleLogFile(named: "stderr-bottle", label: "stderr-launch")
        try paths.ensureDirectoryExists(expectedLaunchLog.deletingLastPathComponent())
        try Data("preexisting-oversized-log-content\n".utf8).write(to: expectedLaunchLog)

        let smallMaxMgr = WineProcessManager(paths: paths, maxLogBytes: 20)
        _ = try await smallMaxMgr.launch(
            bottle: bottle,
            runtime: delayedRuntime,
            executable: "err.exe",
            environment: ["PATH": "/bin:/usr/bin"],
            logLabel: "stderr-launch"
        )
        let runningImmediately = await smallMaxMgr.isRunning(bottle: "stderr-bottle")
        XCTAssertTrue(runningImmediately)

        for _ in 0..<40 {
            let stillRunning = await smallMaxMgr.isRunning(bottle: "stderr-bottle")
            let hasLog = (try? String(contentsOf: expectedLaunchLog, encoding: .utf8))?.contains("stderr-only-line-2-no-newline") == true
            if !stillRunning && hasLog {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let rotatedLaunchLog = expectedLaunchLog.appendingPathExtension("1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotatedLaunchLog.path))

        let readAll = try await smallMaxMgr.readLogs(bottle: "stderr-bottle", maxLines: 100)
        XCTAssertTrue(readAll.contains("==> stderr-launch.log <=="))
        XCTAssertTrue(readAll.contains("stdout-after-launch"))
        XCTAssertTrue(readAll.contains("stderr-only-line-1"))
        XCTAssertTrue(readAll.contains("stderr-only-password=[REDACTED]"))
        XCTAssertFalse(readAll.contains("errSecret99"))
        XCTAssertTrue(readAll.contains("stderr-only-line-2-no-newline"))
    }

    func testRedactCredentialsAndReadLogsCredentialRedaction() async throws {
        // 1. Direct WineProcessManager.redactCredentials(in:) coverage.
        XCTAssertEqual(WineProcessManager.redactCredentials(in: ""), "")

        let benign = "passed check compass=north +login_count=5"
        XCTAssertEqual(WineProcessManager.redactCredentials(in: benign), benign)

        let rawSecrets = """
        password=plainSecret pass=short123
        PASSWORD="quoted secret" 'access_token': 'tok_single' "refresh_token": "tok_double"
        steam_guard_code=XYZ99 auth_token: tok_colon
        Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig
        bearer lowerToken_42
        +login alice alicePass123 -silent
        -login "alice smith" "p@ss w0rd" +app_update 570
        +login 'bob' 'bobSecret'
        password="unclosedPassword
        +login carol "unclosedLoginPass
        """

        let redacted = WineProcessManager.redactCredentials(in: rawSecrets)
        for leaked in [
            "plainSecret", "short123", "quoted secret", "tok_single", "tok_double",
            "XYZ99", "tok_colon", "eyJhbGciOiJIUzI1NiJ9.payload.sig", "lowerToken_42",
            "alicePass123", "p@ss w0rd", "bobSecret", "unclosedPassword", "unclosedLoginPass"
        ] {
            XCTAssertFalse(redacted.contains(leaked), "Secret '\(leaked)' leaked in: \(redacted)")
        }
        XCTAssertTrue(redacted.contains("password=[REDACTED]"))
        XCTAssertTrue(redacted.contains("pass=[REDACTED]"))
        XCTAssertTrue(redacted.contains("PASSWORD=\"[REDACTED]\""))
        XCTAssertTrue(redacted.contains("'access_token': '[REDACTED]'"))
        XCTAssertTrue(redacted.contains("\"refresh_token\": \"[REDACTED]\""))
        XCTAssertTrue(redacted.contains("steam_guard_code=[REDACTED]"))
        XCTAssertTrue(redacted.contains("auth_token: [REDACTED]"))
        XCTAssertTrue(redacted.contains("Authorization: Bearer [REDACTED]"))
        XCTAssertTrue(redacted.contains("bearer [REDACTED]"))
        XCTAssertTrue(redacted.contains("+login alice [REDACTED] -silent"))
        XCTAssertTrue(redacted.contains("-login \"alice smith\" \"[REDACTED]\" +app_update 570"))
        XCTAssertTrue(redacted.contains("+login 'bob' '[REDACTED]'"))
        XCTAssertTrue(redacted.contains("password=\"[REDACTED]"))
        XCTAssertTrue(redacted.contains("+login carol \"[REDACTED]"))

        // Idempotency.
        XCTAssertEqual(WineProcessManager.redactCredentials(in: redacted), redacted)

        // 2. SizeCappedLogWriter redacts before writing to disk.
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let writerLogURL = try paths.bottleLogFile(named: "redact-writer", label: "wine")
        let writer = try SizeCappedLogWriter(logFileURL: writerLogURL, paths: paths)
        writer.write("token check access_token=writerTok123 Authorization: Bearer writerBearer99\n")
        writer.write(Data("+login dave daveSecretPass\n".utf8))
        writer.close()

        let diskWriterText = try String(contentsOf: writerLogURL, encoding: .utf8)
        XCTAssertFalse(diskWriterText.contains("writerTok123"))
        XCTAssertFalse(diskWriterText.contains("writerBearer99"))
        XCTAssertFalse(diskWriterText.contains("daveSecretPass"))
        XCTAssertTrue(diskWriterText.contains("access_token=[REDACTED]"))
        XCTAssertTrue(diskWriterText.contains("Bearer [REDACTED]"))
        XCTAssertTrue(diskWriterText.contains("+login dave [REDACTED]"))

        // 3. WineProcessManager.runAndWait pipe buffering + readLogs redaction.
        let pipeScript = """
        #!/bin/sh
        printf 'pass'
        sleep 0.05
        printf 'word=splitPipeSecret\\n'
        printf 'Bearer pipeBearerSecret\\n'
        printf '+login eve evePipeSecret\\n'
        exit 0
        """
        let runtime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("pipe-rt"),
            wineScriptBody: pipeScript
        )
        let processMgr = WineProcessManager(paths: paths)
        let bottleDir = try paths.bottleDirectory(named: "redact-proc")
        try paths.ensureDirectoryExists(bottleDir)

        let exitResult = try await processMgr.runAndWait(
            bottle: BottleConfig(name: "redact-proc"),
            runtime: runtime,
            executable: "steam.exe",
            environment: ["PATH": "/bin:/usr/bin"],
            logLabel: "steam"
        )
        XCTAssertEqual(exitResult.terminationStatus, 0)

        let diskPipeLog = try String(contentsOf: exitResult.logFileURL, encoding: .utf8)
        XCTAssertFalse(diskPipeLog.contains("splitPipeSecret"))
        XCTAssertFalse(diskPipeLog.contains("pipeBearerSecret"))
        XCTAssertFalse(diskPipeLog.contains("evePipeSecret"))
        XCTAssertTrue(diskPipeLog.contains("password=[REDACTED]"))
        XCTAssertTrue(diskPipeLog.contains("Bearer [REDACTED]"))
        XCTAssertTrue(diskPipeLog.contains("+login eve [REDACTED]"))

        // Also plant an unredacted raw log on disk to verify readLogs redacts on read as well.
        let legacyLogURL = try paths.bottleLogFile(named: "redact-proc", label: "legacy")
        try Data("refresh_token=rawDiskTok\n-login frank frankDiskPass\n".utf8).write(to: legacyLogURL)

        let combinedReadLogs = try await processMgr.readLogs(bottle: "redact-proc", maxLines: 100)
        XCTAssertFalse(combinedReadLogs.contains("rawDiskTok"))
        XCTAssertFalse(combinedReadLogs.contains("frankDiskPass"))
        XCTAssertFalse(combinedReadLogs.contains("splitPipeSecret"))
        XCTAssertTrue(combinedReadLogs.contains("refresh_token=[REDACTED]"))
        XCTAssertTrue(combinedReadLogs.contains("-login frank [REDACTED]"))
        XCTAssertTrue(combinedReadLogs.contains("+login eve [REDACTED]"))
    }

    func testSteamLaunchSteamAndLaunchGameModes() async throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let argsLogURL = home.appendingPathComponent("steam_launch_args.txt")
        let capturedMergedURL = home.appendingPathComponent("merged_on_launch.json")

        let wineScript = """
        #!/bin/sh
        if [ "$1" != "wineboot" ]; then
          compat_status="MISSING"
          if [ -f "$OW_COMPATDB" ]; then
            compat_status="OK"
            cp "$OW_COMPATDB" "\(capturedMergedURL.path)"
          fi
          printf '%s|%s|winedebug=%s|flag=%s\\n' "$*" "$compat_status" "${WINEDEBUG:-UNSET}" "${DOTA_LAUNCH_FLAG:-unset}" >> "\(argsLogURL.path)"
        fi
        exit 0
        """
        let runtime = try TestFixtures.makeScriptedMockRuntime(
            at: home.appendingPathComponent("rt"),
            wineScriptBody: wineScript
        )

        let bottleManager = BottleManager(paths: paths)
        _ = try await bottleManager.create(
            name: "steam",
            runtime: runtime,
            initialConfig: BottleConfig(
                name: "steam",
                perGame: [
                    "570": PerGameOverride(
                        graphicsBackend: .dxvk,
                        env: ["DOTA_LAUNCH_FLAG": "1"]
                    )
                ]
            )
        )

        let driveC = try paths.bottleDriveC(named: "steam")
        let steamExe = driveC.appendingPathComponent("Program Files (x86)/Steam/steam.exe", isDirectory: false)
        try paths.ensureDirectoryExists(steamExe.deletingLastPathComponent())
        try Data([0x4D, 0x5A]).write(to: steamExe)

        let steamManager = SteamManager(paths: paths, bottleManager: bottleManager)
        XCTAssertTrue(try steamManager.isSteamInstalled(inBottle: "steam"))

        // Delete merged.json first to prove launchSteam recreates it atomically before invoking wine.
        try? FileManager.default.removeItem(at: paths.mergedCompatDBFile(bottle: "steam"))

        _ = try await steamManager.launchSteam(
            inBottle: "steam",
            runtime: runtime,
            config: SteamLaunchConfiguration(extraArguments: ["-silent"]),
            environmentOverrides: WineEnvironmentOverrides(
                enableDebugLogging: true,
                debugChannels: "+owcompat,+loaddll"
            )
        )
        for _ in 0..<20 {
            if await !(WineProcessManager(paths: paths).isRunning(bottle: "steam")) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        // Wait for exact lines written by each invocation before launching the next to avoid concurrent shell append races.
        for _ in 0..<20 {
            if let text = try? String(contentsOf: argsLogURL, encoding: .utf8),
               text.split(separator: "\n").count >= 2 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let steamMergedDoc = try JSONDecoder().decode(
            CompatDB.self,
            from: Data(contentsOf: capturedMergedURL)
        )
        XCTAssertEqual(steamMergedDoc.schemaVersion, 1)
        let dotaIdx = try XCTUnwrap(steamMergedDoc.entries.firstIndex { $0.match.steamAppID == 570 && $0.graphicsBackend == .dxvk })
        let steamIdx = try XCTUnwrap(steamMergedDoc.entries.firstIndex { $0.match.exeName == "steam.exe" })
        XCTAssertLessThan(dotaIdx, steamIdx)

        // Delete merged.json again to prove launchGame(.applaunch) recreates it atomically before invoking wine.
        try? FileManager.default.removeItem(at: paths.mergedCompatDBFile(bottle: "steam"))
        try? FileManager.default.removeItem(at: capturedMergedURL)

        _ = try await steamManager.launchGame(
            appID: 570,
            inBottle: "steam",
            runtime: runtime,
            mode: .applaunch,
            config: SteamLaunchConfiguration(extraArguments: ["-novid"]),
            environmentOverrides: WineEnvironmentOverrides(
                enableDebugLogging: true,
                debugChannels: "+err"
            )
        )
        for _ in 0..<20 {
            if let text = try? String(contentsOf: argsLogURL, encoding: .utf8),
               text.split(separator: "\n").count >= 3 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let gameMergedDoc = try JSONDecoder().decode(
            CompatDB.self,
            from: Data(contentsOf: capturedMergedURL)
        )
        let dotaEntry = try XCTUnwrap(gameMergedDoc.entries.first { $0.match.steamAppID == 570 })
        XCTAssertEqual(dotaEntry.graphicsBackend, .dxvk)
        XCTAssertEqual(dotaEntry.env["DOTA_LAUNCH_FLAG"], "1")

        try? FileManager.default.removeItem(at: paths.mergedCompatDBFile(bottle: "steam"))
        _ = try await steamManager.launchGame(
            appID: 570,
            inBottle: "steam",
            runtime: runtime,
            mode: .uri
        )

        for _ in 0..<20 {
            if let text = try? String(contentsOf: argsLogURL, encoding: .utf8),
               text.split(separator: "\n").count >= 4 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: try paths.mergedCompatDBFile(bottle: "steam").path))

        let lines = try String(contentsOf: argsLogURL, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(lines.count, 4)
        // launchSteam first writes the bottle's Retina mode to the registry, which winemac reads.
        XCTAssertEqual(lines[0], "reg add HKCU\\Software\\Wine\\Mac Driver /v RetinaMode /t REG_SZ /d n /f|OK|winedebug=-all|flag=unset")
        XCTAssertEqual(lines[1], "C:\\Program Files (x86)\\Steam\\steam.exe -silent|OK|winedebug=+owcompat,+loaddll|flag=unset")
        // Per-game env stays out of steam.exe: if Steam is not running yet, that process becomes the
        // Steam client, and the runtime hook applies the game's settings inside the game's processes.
        XCTAssertEqual(lines[2], "C:\\Program Files (x86)\\Steam\\steam.exe -applaunch 570 -novid|OK|winedebug=+err|flag=unset")
        XCTAssertEqual(lines[3], "C:\\Program Files (x86)\\Steam\\steam.exe steam://rungameid/570|OK|winedebug=-all|flag=unset")
    }

    func testSteamInstalledGamesLegacyLibraryFoldersFormat() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let paths = OpenWindowPaths(homeDirectory: home)
        let bottleDir = try paths.bottleDirectory(named: "legacy-steam")
        let driveC = try paths.bottleDriveC(named: "legacy-steam")
        let primaryApps = driveC.appendingPathComponent("Program Files (x86)/Steam/steamapps", isDirectory: true)
        let altApps = driveC.appendingPathComponent("LegacyLib/steamapps", isDirectory: true)

        try paths.ensureDirectoryExists(bottleDir)
        try paths.ensureDirectoryExists(primaryApps)
        try paths.ensureDirectoryExists(altApps.appendingPathComponent("common/Portal", isDirectory: true))

        let legacyVDF = """
        "LibraryFolders"
        {
            "TimeNextStatsReport"   "1700000000"
            "1"                     "C:\\\\LegacyLib"
            "2"                     "E:\\\\IgnoredDrive"
        }
        """
        try Data(legacyVDF.utf8).write(to: primaryApps.appendingPathComponent("libraryfolders.vdf"))

        let portalACF = """
        "AppState"
        {
            "appid"         "400"
            "name"          "Portal"
            "installdir"    "Portal"
            "SizeOnDisk"    "4096"
        }
        """
        try Data(portalACF.utf8).write(to: altApps.appendingPathComponent("appmanifest_400.acf"))

        let games = try SteamManager(paths: paths).installedGames(inBottle: "legacy-steam")
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games[0].appID, 400)
        XCTAssertEqual(games[0].name, "Portal")
        XCTAssertEqual(games[0].libraryPath, "C:\\LegacyLib")
        XCTAssertEqual(games[0].hostInstallURL?.lastPathComponent, "Portal")
    }
}
