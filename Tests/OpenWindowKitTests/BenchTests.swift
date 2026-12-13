import Foundation
import XCTest
@testable import OpenWindowKit

final class BenchTests: XCTestCase {
    func testStatisticsFromSteadyAndStutteringFrames() throws {
        // 1000 frames at 10 ms, with 10 of them at 50 ms.
        var timestamps: [UInt64] = [0]
        for index in 1...1000 {
            let interval: UInt64 = index % 100 == 0 ? 50_000_000 : 10_000_000
            timestamps.append(timestamps[index - 1] + interval)
        }
        let stats = try XCTUnwrap(FrameStatistics.compute(timestamps: timestamps.shuffled()))
        XCTAssertEqual(stats.frames, 1000)
        XCTAssertEqual(stats.seconds, 10.4, accuracy: 1e-9)
        XCTAssertEqual(stats.averageFPS, 1000 / 10.4, accuracy: 1e-9)
        XCTAssertEqual(stats.frameTimeP50Ms, 10, accuracy: 1e-9)
        XCTAssertEqual(stats.frameTimeP99Ms, 10, accuracy: 1e-9)
        XCTAssertEqual(stats.frameTimeMaxMs, 50, accuracy: 1e-9)
        // The slowest 1% (10 frames) are the 50 ms frames; the slowest 0.1% is one of them.
        XCTAssertEqual(stats.low1PercentFPS, 20, accuracy: 1e-9)
        XCTAssertEqual(stats.low01PercentFPS, 20, accuracy: 1e-9)
        XCTAssertNil(FrameStatistics.compute(timestamps: [5]))
        XCTAssertNil(FrameStatistics.compute(timestamps: [5, 5]))
    }

    func testFrameLogParsingAndBusiestLayerWindow() throws {
        let text = """
        # openwindow frame log 1 pid=4242 image=Game-Win64-Shipping.exe clock=uptime-raw-ns
        1000 7f00aa
        2000 7f00aa
        2500 7f00bb
        3000 7f00aa
        not a frame line
        4000 7f00aa
        """
        let log = FrameLog.parse(text.replacingOccurrences(of: "\n", with: "\r\n"), fallbackPID: 1)
        XCTAssertEqual(log.pid, 4242)
        XCTAssertEqual(log.image, "Game-Win64-Shipping.exe")
        XCTAssertEqual(log.layers[0x7f00aa], [1000, 2000, 3000, 4000])
        XCTAssertEqual(log.layers[0x7f00bb], [2500])
        let busiest = try XCTUnwrap(FrameLog.busiestLayer(in: [log], from: 1500, to: 3500))
        XCTAssertEqual(busiest.layer, 0x7f00aa)
        XCTAssertEqual(busiest.timestamps, [2000, 3000])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "10 1\n20 1\n".write(to: directory.appendingPathComponent("frames-77.log"), atomically: true, encoding: .utf8)
        try "ignored".write(to: directory.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        let logs = FrameLog.readAll(in: directory)
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs.first?.pid, 77)
    }

    func testVariantParsing() throws {
        let plain = try BenchVariant(parsing: "default")
        XCTAssertEqual(plain.name, "default")
        XCTAssertTrue(plain.settings.isEmpty)
        let empty = try BenchVariant(parsing: "baseline=")
        XCTAssertTrue(empty.settings.isEmpty)
        let variant = try BenchVariant(parsing: "dxmt-hud=backend=dxmt,metalHUD=true,env.DXMT_LOG_LEVEL=info")
        XCTAssertEqual(variant.name, "dxmt-hud")
        XCTAssertEqual(variant.settings.map(\.key), [.graphicsBackend, .metalHUD, .env("DXMT_LOG_LEVEL")])
        XCTAssertEqual(variant.settingsDescription, ["backend": "dxmt", "metalHUD": "true", "env.DXMT_LOG_LEVEL": "info"])
        XCTAssertThrowsError(try BenchVariant(parsing: "=backend=dxmt"))
        XCTAssertThrowsError(try BenchVariant(parsing: "bad name=backend=dxmt"))
        XCTAssertThrowsError(try BenchVariant(parsing: "x=backend"))
        XCTAssertThrowsError(try BenchVariant(parsing: "x=backend=vulkan"))
    }

    func testGameProcessMatchingByWindowsCommandLine() {
        let processes = [
            GameProcesses.Process(pid: 1, command: "C:\\Program Files (x86)\\Steam\\steam.exe "),
            GameProcesses.Process(pid: 2, command: "C:\\Program Files (x86)\\Steam\\steamapps\\common\\One-armed cook\\OAC.exe "),
            GameProcesses.Process(pid: 3, command: "\"C:\\Program Files (x86)\\Steam\\steamapps\\common\\One-armed cook\\OAC\\Binaries\\Win64\\OAC-Win64-Shipping.exe\" OAC"),
            GameProcesses.Process(pid: 4, command: "/usr/bin/ssh-agent"),
        ]
        let prefix = "C:\\Program Files (x86)\\Steam\\steamapps\\common\\One-armed cook\\"
        XCTAssertEqual(GameProcesses.matching(prefix: prefix, in: processes).map(\.pid), [2, 3])
        XCTAssertEqual(GameProcesses.runningSteamGames(in: processes).map(\.pid), [2, 3])
    }

    func testSteamGameProcessLogTrackedPIDsWithCRLF() {
        let text = [
            "[2026-12-09 18:05:00] AppID 1977530 adding PID 2296 as a tracked process \"\"C:\\Games\\OAC.exe\"\"",
            "[2026-12-09 18:05:01] AppID 1977530 adding PID 2308 as a tracked process \"\"C:\\Games\\OAC-Win64-Shipping.exe\" OAC \"",
            "[2026-12-09 18:05:02] AppID 460920 adding PID 9999 as a tracked process \"x\"",
            "[2026-12-09 18:05:03] AppID 1977530 adding PID 2296 as a tracked process \"again\"",
            "[2026-12-09 18:05:59] AppID 1977530 no longer tracking PID 2308, exit code 0",
        ].joined(separator: "\r\n")
        XCTAssertEqual(SteamGameProcessLog.trackedPIDs(in: text, appID: 1977530), [2296, 2308])
        XCTAssertEqual(SteamGameProcessLog.trackedPIDs(in: text, appID: 460920), [9999])
    }

    func testSteamRunningListFollowsAddAndRemoveLines() {
        // A Steep launch whose Ubisoft launcher stub never started the game: the stub stays tracked,
        // so Steam keeps the app on its running list until it is closed.
        let quit = [
            "[2026-12-09 23:15:42] AppID 460920 adding PID 4160 as a tracked process \"Steep.exe\"",
            "[2026-12-09 23:17:40] AppID 460920 no longer tracking PID 4160, exit code 0",
            "[2026-12-09 23:17:40] Remove 460920 from running list",
        ]
        let stuck = [
            "[2026-12-09 23:17:51] AppID 460920 adding PID 2480 as a tracked process \"steep.exe\"",
            "[2026-12-09 23:17:56] AppID 460920 adding PID 3912 as a tracked process \"UbisoftGameLauncher.exe\"",
            "[2026-12-09 23:42:56] AppID 1977530 adding PID 2652 as a tracked process \"OAC.exe\"",
        ]
        let cleared = [
            "[2026-12-09 23:45:02] AppID 460920 no longer tracking PID 3912, exit code 1",
            "[2026-12-09 23:45:02] Remove 460920 from running list",
        ]
        func text(_ lines: [String]) -> String { lines.joined(separator: "\r\n") + "\r\n" }
        XCTAssertFalse(SteamGameProcessLog.isListedAsRunning(in: text(quit), appID: 460920))
        XCTAssertTrue(SteamGameProcessLog.isListedAsRunning(in: text(quit + stuck), appID: 460920))
        XCTAssertTrue(SteamGameProcessLog.isListedAsRunning(in: text(quit + stuck), appID: 1977530))
        XCTAssertFalse(SteamGameProcessLog.isListedAsRunning(in: text(quit + stuck + cleared), appID: 460920))
        XCTAssertFalse(SteamGameProcessLog.isListedAsRunning(in: "", appID: 460920))
    }
}
