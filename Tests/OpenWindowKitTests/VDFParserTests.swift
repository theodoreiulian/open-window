import Foundation
import XCTest
@testable import OpenWindowKit

final class VDFParserTests: XCTestCase {
    func testModernLibraryFoldersVDF() throws {
        let modernVDF = """
        "libraryfolders"
        {
            "0"
            {
                "path"      "C:\\\\Program Files (x86)\\\\Steam"
                "label"     ""
                "contentid" "1234567890"
                "apps"
                {
                    "570"   "54231234567"
                    "730"   "32109876543"
                }
            }
            "1"
            {
                "path"      "C:\\\\Games\\\\SteamLibrary"
                "label"     "Secondary"
                "apps"
                {
                    "440"   "25000000000"
                }
            }
        }
        """

        let root = try VDFParser.parse(modernVDF)
        let folders = try XCTUnwrap(root.object(forKey: "LIBRARYFOLDERS"))
        let slot0 = try XCTUnwrap(folders.object(forKey: "0"))
        XCTAssertEqual(slot0.string(forKey: "PATH"), "C:\\Program Files (x86)\\Steam")
        let apps0 = try XCTUnwrap(slot0.object(forKey: "Apps"))
        XCTAssertEqual(apps0.uint64(forKey: "570"), 54_231_234_567)
        XCTAssertEqual(apps0.uint64(forKey: "730"), 32_109_876_543)

        let slot1 = try XCTUnwrap(folders.object(forKey: "1"))
        XCTAssertEqual(slot1.string(forKey: "path"), "C:\\Games\\SteamLibrary")
        XCTAssertEqual(slot1.string(forKey: "label"), "Secondary")
        XCTAssertEqual(slot1.object(forKey: "apps")?.uint64(forKey: "440"), 25_000_000_000)
    }

    func testLegacyLibraryFoldersVDF() throws {
        let legacyVDF = """
        "LibraryFolders"
        {
            "TimeNextStatsReport"       "1700000000"
            "ContentStatsID"            "-987654321"
            "1"     "C:\\\\SteamLib"
            "2"     "D:\\\\ExternalSteam"
        }
        """

        let root = try VDFParser.parse(legacyVDF)
        let folders = try XCTUnwrap(root.object(forKey: "libraryfolders"))
        XCTAssertEqual(folders.int(forKey: "timenextstatsreport"), 1_700_000_000)
        XCTAssertEqual(folders.string(forKey: "1"), "C:\\SteamLib")
        XCTAssertEqual(folders.string(forKey: "2"), "D:\\ExternalSteam")
    }

    func testRealWorldAppManifestACFAndCaseInsensitiveLookups() throws {
        let acf = """
        "AppState"
        {
            "appid"             "570"
            "Universe"          "1"
            "name"              "Dota 2"
            "StateFlags"        "4"
            "installdir"        "dota 2 beta"
            "LastUpdated"       "1733500000"
            "SizeOnDisk"        "54231234567"
            "BuildID"           "16500123"
            "UserConfig"
            {
                "language"      "english"
            }
            "MountedDepots"
            {
                "571"           "12345"
                "571"           "67890"
            }
        }
        """

        let root = try VDFParser.parse(acf)
        let appState = try XCTUnwrap(root.object(forKey: "appstate"))
        XCTAssertEqual(appState.int(forKey: "APPID"), 570)
        XCTAssertEqual(appState.string(forKey: "Name"), "Dota 2")
        XCTAssertEqual(appState.int(forKey: "stateflags"), 4)
        XCTAssertEqual(appState.string(forKey: "INSTALLDIR"), "dota 2 beta")
        XCTAssertEqual(appState.uint64(forKey: "sizeondisk"), 54_231_234_567)
        XCTAssertEqual(appState.object(forKey: "userconfig")?.string(forKey: "LANGUAGE"), "english")

        let depots = try XCTUnwrap(appState.object(forKey: "mounteddepots"))
        XCTAssertEqual(depots.allValues(forKey: "571"), [.string("12345"), .string("67890")])
    }

    func testEscapesBOMCommentsAndUnquotedTokens() throws {
        let home = try TestFixtures.makeTempHome(testCase: self)
        let vdfText = "\u{FEFF}// Leading file comment\r\n" + #"""
        // Second comment line
        unquoted_root
        {
            "escaped"   "quote=\" backslash=\\ newline=\n tab=\t"
            "url"       "https://cdn.example.com/client//installer?a=1" // trailing comment
            "literal"   "C:\Program Files\Steam"
            bare_key    bare_value
            "multi"
            {
                k1  "v1" // comment after string
                k2  v2
            }
        }
        """#

        let vdfFile = home.appendingPathComponent("test.vdf")
        try Data(vdfText.utf8).write(to: vdfFile)

        let parsedFromString = try VDFParser.parse(vdfText)
        let parsedFromFile = try VDFParser.parse(fileAt: vdfFile)
        XCTAssertEqual(parsedFromString, parsedFromFile)

        let obj = try XCTUnwrap(parsedFromFile.object(forKey: "UNQUOTED_ROOT"))
        XCTAssertEqual(obj.string(forKey: "escaped"), "quote=\" backslash=\\ newline=\n tab=\t")
        XCTAssertEqual(obj.string(forKey: "url"), "https://cdn.example.com/client//installer?a=1")
        XCTAssertEqual(obj.string(forKey: "literal"), "C:\\Program Files\\Steam")
        XCTAssertEqual(obj.string(forKey: "bare_key"), "bare_value")
        XCTAssertEqual(obj.object(forKey: "multi")?.string(forKey: "k1"), "v1")
        XCTAssertEqual(obj.object(forKey: "multi")?.string(forKey: "k2"), "v2")
    }

    func testMalformedSyntaxThrowsWithAccurateLineNumbers() {
        // Missing closing brace: opening brace is on line 2.
        let missingBrace = """
        "root"
        {
            "key" "value"
        """
        XCTAssertThrowsError(try VDFParser.parse(missingBrace)) { error in
            guard case let .vdfParseError(line, _) = error as? OpenWindowError else {
                return XCTFail("Expected vdfParseError, got \(error)")
            }
            XCTAssertEqual(line, 2)
        }

        // Unexpected closing brace on line 4.
        let unexpectedBrace = """
        "root"
        {
            "key" "value"
        }
        }
        """
        XCTAssertThrowsError(try VDFParser.parse(unexpectedBrace)) { error in
            guard case let .vdfParseError(line, _) = error as? OpenWindowError else {
                return XCTFail("Expected vdfParseError, got \(error)")
            }
            XCTAssertEqual(line, 5)
        }

        // Truncated quoted string starting on line 3.
        let truncatedString = """
        "root"
        {
            "key" "unterminated
        }
        """
        XCTAssertThrowsError(try VDFParser.parse(truncatedString)) { error in
            guard case let .vdfParseError(line, _) = error as? OpenWindowError else {
                return XCTFail("Expected vdfParseError, got \(error)")
            }
            XCTAssertEqual(line, 3)
        }

        // Dangling key at EOF on line 3.
        let danglingKeyEOF = """
        "root"
        {
            "orphan_key"
        """
        XCTAssertThrowsError(try VDFParser.parse(danglingKeyEOF)) { error in
            guard case let .vdfParseError(line, _) = error as? OpenWindowError else {
                return XCTFail("Expected vdfParseError, got \(error)")
            }
            XCTAssertEqual(line, 3)
        }

        // Dangling key followed by '}' on line 4.
        let danglingKeyBeforeClose = """
        "root"
        {
            "orphan_key"
        }
        """
        XCTAssertThrowsError(try VDFParser.parse(danglingKeyBeforeClose)) { error in
            guard case let .vdfParseError(line, _) = error as? OpenWindowError else {
                return XCTFail("Expected vdfParseError, got \(error)")
            }
            XCTAssertEqual(line, 4)
        }
    }
}
