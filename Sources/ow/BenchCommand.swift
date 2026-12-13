import ArgumentParser
import Darwin
import Foundation
import OpenWindowKit

struct BenchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bench",
        abstract: "Benchmark a Steam game's frame times under per-game setting variants.",
        discussion: """
        Steam must already be running in the bottle (ow steam launch). For each variant and run, the
        variant's settings and OPENWINDOW_FRAME_LOG are stored as a temporary per-game override for the
        app ID, and the game is started through Steam. After the game's window appears and the warm-up
        passes, frame times are sampled for the duration from the runtime hook's CAMetalLayer frame log.
        The game is then closed (taskkill of the processes Steam tracks for the app, forced if needed;
        Steam itself is never touched) and the original override is restored. Before each run the
        command waits while any Steam game is running, instead of closing it.

        Variants: --variant NAME[=KEY=VALUE,KEY=VALUE] with the keys of `ow game set`, for example
        --variant dxmt=backend=dxmt --variant hud=metalHUD=true,env.DXMT_LOG_LEVEL=info
        Without --variant, one variant named "default" runs with the current settings.
        Results are written as JSON to ~/Library/Caches/OpenWindow/bench/.
        """
    )

    @Argument(help: "Bottle name.")
    var bottle: String

    @Argument(help: "Steam app ID.")
    var appID: Int

    @Option(name: .customLong("variant"), help: "NAME[=KEY=VALUE,...] (repeatable).")
    var variants: [String] = []

    @Option(name: .customLong("warmup"), help: "Seconds to wait after the game window appears.")
    var warmup: Double = 30

    @Option(name: .customLong("duration"), help: "Seconds to sample frame times.")
    var duration: Double = 60

    @Option(name: .customLong("runs"), help: "Runs per variant.")
    var runs: Int = 3

    @Option(name: .customLong("launch-timeout"), help: "Seconds to wait for the game window.")
    var launchTimeout: Double = 240

    @Option(name: .customLong("idle-wait"), help: "Seconds to wait for another running game to quit.")
    var idleWait: Double = 1800

    @Option(name: .customLong("cooldown"), help: "Seconds to wait after the game has quit.")
    var cooldown: Double = 10

    @Flag(name: .customLong("screenshot"), help: "Capture the game window halfway through each measurement.")
    var screenshot: Bool = false

    @Flag(name: .customLong("interleave"), help: "Run the variants round-robin (run 1 of each, then run 2...).")
    var interleave: Bool = false

    @Flag(name: .customLong("json"), help: "Print the JSON report.")
    var json: Bool = false

    func validate() throws {
        try CLIPathValidation.validatePositiveInt(appID, label: "<app-id>")
        try CLIPathValidation.validatePositiveInt(runs, label: "--runs")
        guard warmup >= 0, duration >= 1, launchTimeout >= 10, idleWait >= 0, cooldown >= 0 else {
            throw ValidationError("--duration must be at least 1 s and --launch-timeout at least 10 s.")
        }
    }

    func run() async throws {
        let parsedVariants = try (variants.isEmpty ? ["default"] : variants).map { try BenchVariant(parsing: $0) }
        guard Set(parsedVariants.map(\.name)).count == parsedVariants.count else {
            throw ValidationError("Variant names must be unique.")
        }
        let bench = try BenchSession(
            bottleName: bottle, appID: appID, warmup: warmup, duration: duration, runs: runs,
            launchTimeout: launchTimeout, idleWait: idleWait, cooldown: cooldown, screenshot: screenshot, quiet: json
        )
        let report = try await bench.run(variants: parsedVariants, interleave: interleave)
        if json {
            try CLIOutput.printJSON(report)
        } else {
            BenchSession.printSummary(report)
        }
    }
}

// MARK: - Report

struct BenchRunResult: Codable {
    let run: Int
    let ok: Bool
    let error: String?
    let windowSeconds: Double?
    let process: String?
    let pid: Int32?
    let stats: FrameStatistics?
    /// CPU use of the presenting process, in percent of one core.
    let cpuPercent: Double?
    /// CPU use of all the game's processes, in percent of one core.
    let cpuPercentAllProcesses: Double?
    /// Not measured: the frame log carries no GPU timing.
    let gpuMs: Double?
    /// Window capture taken halfway through the measurement (--screenshot).
    var screenshot: String? = nil
    /// The presenting process's busiest threads during the measurement.
    var threads: [BenchThread]? = nil
}

struct BenchThread: Codable {
    let threadID: UInt64
    /// Mach base priority: 31 default QoS, 37 user-initiated, 47 user-interactive, 20 utility.
    let priority: Int32
    let currentPriority: Int32
    /// CPU use during the measurement, in percent of one core.
    let cpuPercent: Double
}

struct BenchVariantSummary: Codable {
    let runs: Int
    let averageFPSMean: Double
    let averageFPSStdDev: Double
    let averageFPSMin: Double
    let averageFPSMax: Double
    let low1PercentFPSMean: Double
    let low01PercentFPSMean: Double
    let frameTimeP50MsMean: Double
    let frameTimeP95MsMean: Double
    let frameTimeP99MsMean: Double
    let cpuPercentMean: Double?
}

struct BenchVariantReport: Codable {
    let name: String
    let settings: [String: String]
    let runs: [BenchRunResult]
    let summary: BenchVariantSummary?
}

struct BenchReport: Codable {
    let schemaVersion: Int
    let bottle: String
    let appID: Int
    let game: String
    let startedAt: Date
    let finishedAt: Date
    let machine: [String: String]
    let runtime: [String: String]
    let frameSource: String
    let warmupSeconds: Double
    let durationSeconds: Double
    let variants: [BenchVariantReport]
    var reportPath: String?
}

// MARK: - Session

final class BenchSession {
    let bottleName: String
    let appID: Int
    let warmup: Double
    let duration: Double
    let runs: Int
    let launchTimeout: Double
    let idleWait: Double
    let cooldown: Double
    let screenshot: Bool
    let quiet: Bool

    let paths: OpenWindowPaths
    let processManager: WineProcessManager
    let bottleManager: BottleManager
    let steamManager: SteamManager
    let runtime: WineRuntime
    let d3dmetal: D3DMetalComponent?
    let game: SteamGame
    let installPrefix: String
    let gameKey: String
    let originalOverride: PerGameOverride?
    let reportDirectory: URL

    init(bottleName: String, appID: Int, warmup: Double, duration: Double, runs: Int, launchTimeout: Double,
         idleWait: Double, cooldown: Double, screenshot: Bool, quiet: Bool) throws {
        self.bottleName = bottleName
        self.appID = appID
        self.warmup = warmup
        self.duration = duration
        self.runs = runs
        self.launchTimeout = launchTimeout
        self.idleWait = idleWait
        self.cooldown = cooldown
        self.screenshot = screenshot
        self.quiet = quiet

        paths = CLIPaths.resolve()
        processManager = WineProcessManager(paths: paths)
        bottleManager = BottleManager(paths: paths, processManager: processManager)
        steamManager = SteamManager(paths: paths, bottleManager: bottleManager, processManager: processManager)
        runtime = try WineRuntime.locate()
        d3dmetal = try? D3DMetalManager(paths: paths).latest()

        let config = try bottleManager.load(named: bottleName)
        guard let game = try steamManager.installedGames(inBottle: config.name).first(where: { $0.appID == appID }) else {
            throw ValidationError("App \(appID) is not installed in bottle '\(config.name)'.")
        }
        self.game = game
        installPrefix = "\(game.libraryPath)\\steamapps\\common\\\(game.installDir)\\"
        gameKey = try PerGameSettings.gameKey(for: String(appID))
        // A run interrupted before it restored the override leaves OPENWINDOW_FRAME_LOG behind.
        var original = try PerGameSettings.override(for: String(appID), in: config)
        original?.env?.removeValue(forKey: FrameLog.environmentVariable)
        if original?.env?.isEmpty == true { original?.env = nil }
        originalOverride = original.flatMap { PerGameSettings.isEmpty($0) ? nil : $0 }

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        reportDirectory = paths.cachesRoot
            .appendingPathComponent("bench", isDirectory: true)
            .appendingPathComponent("\(config.name)-\(appID)-\(stamp)", isDirectory: true)
    }

    func log(_ message: String) {
        guard !quiet else { return }
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        CLIOutput.printStderr("[\(time)] \(message)")
    }

    func run(variants: [BenchVariant], interleave: Bool = false) async throws -> BenchReport {
        try paths.ensureDirectoryExists(reportDirectory)
        try paths.assertContainedInFootprint(reportDirectory)
        try requireSteamRunning()
        let restore = installSignalRestore()
        defer { restore.cancel() }

        let startedAt = Date()
        // Sequential: every run of a variant in turn. Interleaved: run 1 of each variant, then run 2...
        let order: [(variant: Int, run: Int)] = interleave
            ? (1...runs).flatMap { run in variants.indices.map { ($0, run) } }
            : variants.indices.flatMap { variant in (1...runs).map { (variant, $0) } }
        var results = Array(repeating: [BenchRunResult](), count: variants.count)
        let sessionLogOffset = gameProcessLogSize()
        for step in order {
            let variant = variants[step.variant]
            log("\(variant.name) run \(step.run)/\(runs)")
            let result = await runOnce(variant: variant, index: step.run, sessionLogOffset: sessionLogOffset)
            if let error = result.error { log("  failed: \(error)") }
            if let stats = result.stats {
                log(String(format: "  %.1f FPS avg, 1%% low %.1f, p99 %.2f ms over %d frames",
                           stats.averageFPS, stats.low1PercentFPS, stats.frameTimeP99Ms, stats.frames))
            }
            results[step.variant].append(result)
        }
        let reports = variants.indices.map { index in
            BenchVariantReport(name: variants[index].name, settings: variants[index].settingsDescription,
                               runs: results[index], summary: Self.summarize(results[index]))
        }

        var report = BenchReport(
            schemaVersion: 1, bottle: bottleName, appID: appID, game: game.name, startedAt: startedAt,
            finishedAt: Date(), machine: Self.machineInfo(),
            runtime: ["version": runtime.manifest.version, "source": runtime.source.rawValue],
            frameSource: "runtime hook OPENWINDOW_FRAME_LOG: -[CAMetalLayer nextDrawable] timestamps (CLOCK_UPTIME_RAW) of the busiest layer",
            warmupSeconds: warmup, durationSeconds: duration, variants: reports, reportPath: nil
        )
        let file = reportDirectory.appendingPathComponent("report.json")
        report.reportPath = file.path
        let encoder = CLIOutput.makeJSONEncoder()
        try encoder.encode(report).write(to: file, options: .atomic)
        log("Report: \(file.path)")
        return report
    }

    // MARK: One run

    private func runOnce(variant: BenchVariant, index: Int, sessionLogOffset: UInt64) async -> BenchRunResult {
        let frameDirectory = reportDirectory.appendingPathComponent("\(variant.name)-\(index)", isDirectory: true)
        func failure(_ message: String, window: Double? = nil) -> BenchRunResult {
            BenchRunResult(run: index, ok: false, error: message, windowSeconds: window, process: nil, pid: nil,
                           stats: nil, cpuPercent: nil, cpuPercentAllProcesses: nil, gpuMs: nil)
        }
        do {
            try await waitForIdle()
            try paths.ensureDirectoryExists(frameDirectory)
            var temporary = originalOverride ?? PerGameOverride()
            for setting in variant.settings {
                try PerGameSettings.apply(setting.key, value: setting.value, to: &temporary)
            }
            var env = temporary.env ?? [:]
            env[FrameLog.environmentVariable] = frameDirectory.path
            temporary.env = env
            try PerGameSettings.store(temporary, for: gameKey, bottle: bottleName, manager: bottleManager, paths: paths)
        } catch {
            restoreOverride()
            return failure("setup: \(error.localizedDescription)")
        }

        // A launcher an earlier run could not close keeps the app on Steam's running list, and Steam
        // then ignores the launch: close what Steam tracked since the session started, or give up fast.
        if appListedAsRunning(since: sessionLogOffset) {
            log("  Steam still lists the game as running; closing the processes it tracks")
            await quitGame(logOffset: sessionLogOffset)
            if appListedAsRunning(since: sessionLogOffset) {
                restoreOverride()
                return failure("Steam still lists app \(appID) as running")
            }
        }
        let logOffset = gameProcessLogSize()
        let launchedAt = GameProcesses.uptimeNanoseconds()
        var result: BenchRunResult
        do {
            _ = try await steamManager.launchGame(appID: appID, inBottle: bottleName, runtime: runtime, d3dmetal: d3dmetal)
            guard let windowSeconds = try await waitForWindow(since: launchedAt) else {
                result = failure("no game window within \(Int(launchTimeout)) s")
                await quitGame(logOffset: logOffset)
                restoreOverride()
                return result
            }
            log(String(format: "  window after %.0f s, warming up %.0f s", windowSeconds, warmup))
            try await Task.sleep(nanoseconds: UInt64(warmup * 1_000_000_000))
            let before = cpuTimes()
            let threadsBefore = threadTimes()
            let start = GameProcesses.uptimeNanoseconds()
            var capture: String?
            if screenshot {
                try await Task.sleep(nanoseconds: UInt64(duration / 2 * 1_000_000_000))
                capture = captureWindow(to: frameDirectory.appendingPathComponent("window.png"))
                try await Task.sleep(nanoseconds: UInt64(duration / 2 * 1_000_000_000))
            } else {
                try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            }
            let end = GameProcesses.uptimeNanoseconds()
            let after = cpuTimes()
            let threadsAfter = threadTimes()
            if GameProcesses.screenIsLocked() {
                result = failure("the screen locked during the measurement", window: windowSeconds)
                await quitGame(logOffset: logOffset)
                restoreOverride()
                return result
            }
            let logs = FrameLog.readAll(in: frameDirectory)
            if let busiest = FrameLog.busiestLayer(in: logs, from: start, to: end),
               let stats = FrameStatistics.compute(timestamps: busiest.timestamps) {
                let elapsed = Double(end - start)
                let pid = busiest.log.pid
                let cpu = cpuPercent(pid: pid, before: before, after: after, elapsed: elapsed)
                let total = after.keys.reduce(0.0) { sum, key in
                    sum + (cpuPercent(pid: key, before: before, after: after, elapsed: elapsed) ?? 0)
                }
                result = BenchRunResult(run: index, ok: true, error: nil, windowSeconds: windowSeconds,
                                        process: busiest.log.image, pid: pid, stats: stats, cpuPercent: cpu,
                                        cpuPercentAllProcesses: total, gpuMs: nil, screenshot: capture)
                result.threads = Self.busiestThreads(before: threadsBefore[pid] ?? [], after: threadsAfter[pid] ?? [],
                                                     elapsed: elapsed)
            } else {
                result = failure("no frames in the frame log (\(logs.count) process logs)", window: windowSeconds)
            }
        } catch {
            result = failure(error.localizedDescription)
        }
        await quitGame(logOffset: logOffset)
        restoreOverride()
        if cooldown > 0 { try? await Task.sleep(nanoseconds: UInt64(cooldown * 1_000_000_000)) }
        return result
    }

    // MARK: Steps

    private func requireSteamRunning() throws {
        let bottleDir = try paths.bottleDirectory(named: bottleName)
        let steam = GameProcesses.all().filter { $0.command.lowercased().contains("\\steam\\steam.exe") }
        guard steam.contains(where: { GameProcesses.process($0.pid, hasFilesUnder: bottleDir) }) else {
            throw ValidationError("Steam is not running in bottle '\(bottleName)'. Start it with: ow steam launch --bottle \(bottleName)")
        }
    }

    /// Waits until no Steam game is running (the user may be playing) and the screen is unlocked.
    /// Under the lock screen macOS presents a game differently (the Metal HUD reports Direct
    /// instead of Composited, and frames are paced at the panel's refresh rate), so runs taken
    /// while locked are not comparable with runs taken while unlocked.
    private func waitForIdle() async throws {
        let deadline = Date().addingTimeInterval(idleWait)
        var announcedGame = false
        var announcedLock = false
        while true {
            let busy = GameProcesses.runningSteamGames()
            let locked = GameProcesses.screenIsLocked()
            if busy.isEmpty && !locked { return }
            guard Date() < deadline else {
                if let game = busy.first {
                    throw ValidationError("A game is still running (\(game.command)); not closing it.")
                }
                throw ValidationError("The screen is still locked; runs taken under the lock screen are not comparable.")
            }
            if let game = busy.first, !announcedGame {
                log("A game is running (\(game.command.prefix(80))). Waiting for it to quit.")
                announcedGame = true
            }
            if locked && !announcedLock {
                log("The screen is locked. Waiting for it to be unlocked.")
                announcedLock = true
            }
            try await Task.sleep(nanoseconds: 15_000_000_000)
        }
    }

    /// Seconds from launch until the game owns a window of at least 320x240 points.
    private func waitForWindow(since launchedAt: UInt64) async throws -> Double? {
        let deadline = Date().addingTimeInterval(launchTimeout)
        while Date() < deadline {
            let pids = Set(GameProcesses.matching(prefix: installPrefix).map(\.pid))
            if GameProcesses.windows(ownedBy: pids).contains(where: { $0.width >= 320 && $0.height >= 240 }) {
                return Double(GameProcesses.uptimeNanoseconds() - launchedAt) / 1_000_000_000
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return nil
    }

    /// Captures the game's largest on-screen window with screencapture; returns the file path.
    /// Wine processes also own hidden 500x500 windows, which can be larger than a game window
    /// that Retina mode made small.
    private func captureWindow(to file: URL) -> String? {
        let pids = Set(GameProcesses.matching(prefix: installPrefix).map(\.pid))
        let windows = GameProcesses.windows(ownedBy: pids)
        guard let window = windows.first(where: \.onScreen) ?? windows.first else { return nil }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", String(window.windowID), file.path]
        do { try task.run() } catch { return nil }
        task.waitUntilExit()
        return task.terminationStatus == 0 ? file.path : nil
    }

    private func threadTimes() -> [Int32: [GameProcesses.ThreadSample]] {
        var samples: [Int32: [GameProcesses.ThreadSample]] = [:]
        for process in GameProcesses.matching(prefix: installPrefix) {
            samples[process.pid] = GameProcesses.threads(pid: process.pid)
        }
        return samples
    }

    /// The eight threads that used the most CPU between the two samples (at least 1% of a core).
    static func busiestThreads(before: [GameProcesses.ThreadSample], after: [GameProcesses.ThreadSample],
                               elapsed: Double) -> [BenchThread] {
        let start = Dictionary(before.map { ($0.threadID, $0.cpuNanoseconds) }, uniquingKeysWith: { first, _ in first })
        let used = after.compactMap { thread -> BenchThread? in
            guard let initial = start[thread.threadID], thread.cpuNanoseconds >= initial, elapsed > 0 else { return nil }
            let percent = Double(thread.cpuNanoseconds - initial) / elapsed * 100
            return percent >= 1 ? BenchThread(threadID: thread.threadID, priority: thread.priority,
                                              currentPriority: thread.currentPriority, cpuPercent: percent) : nil
        }
        return Array(used.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(8))
    }

    private func cpuTimes() -> [Int32: UInt64] {
        var times: [Int32: UInt64] = [:]
        for process in GameProcesses.matching(prefix: installPrefix) {
            if let time = GameProcesses.cpuTimeNanoseconds(pid: process.pid) { times[process.pid] = time }
        }
        return times
    }

    private func cpuPercent(pid: Int32, before: [Int32: UInt64], after: [Int32: UInt64], elapsed: Double) -> Double? {
        guard let start = before[pid], let end = after[pid], end >= start, elapsed > 0 else { return nil }
        return Double(end - start) / elapsed * 100
    }

    // MARK: Quitting

    private var gameProcessLogURL: URL? {
        (try? steamManager.steamExecutableURL(inBottle: bottleName))?
            .deletingLastPathComponent()
            .appendingPathComponent("logs/gameprocess_log.txt")
    }

    private func gameProcessLogSize() -> UInt64 {
        guard let url = gameProcessLogURL,
              let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else { return 0 }
        return size.uint64Value
    }

    /// Windows PIDs Steam started tracking for the app since `offset` in gameprocess_log.txt.
    private func trackedWindowsPIDs(since offset: UInt64) -> [Int] {
        guard let url = gameProcessLogURL, let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        return SteamGameProcessLog.trackedPIDs(in: text, appID: appID)
    }

    private func taskkill(_ pids: [Int], force: Bool) async {
        guard !pids.isEmpty, let config = try? bottleManager.load(named: bottleName),
              let bottleDir = try? paths.bottleDirectory(named: bottleName) else { return }
        let environment = WineEnvironment.build(bottle: config, bottleDirectory: bottleDir, runtime: runtime,
                                                paths: paths, d3dmetal: d3dmetal)
        let arguments = (force ? ["/f"] : []) + pids.flatMap { ["/pid", String($0)] }
        _ = try? await processManager.runAndWait(bottle: config, runtime: runtime, executable: "taskkill",
                                                 arguments: arguments, environment: environment,
                                                 logLabel: "bench-taskkill")
    }

    /// Whether Steam lists the app as running, from the gameprocess_log.txt lines since `offset`.
    private func appListedAsRunning(since offset: UInt64) -> Bool {
        guard let url = gameProcessLogURL, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        return SteamGameProcessLog.isListedAsRunning(in: text, appID: appID)
    }

    /// Waits until no process is left in the install folder and Steam no longer lists the app as
    /// running. Steam's list is the condition for the next launch to work: launchers live outside
    /// the install folder.
    private func waitForGameExit(since offset: UInt64, seconds: Double) async -> Bool {
        func exited() -> Bool {
            GameProcesses.matching(prefix: installPrefix).isEmpty && !appListedAsRunning(since: offset)
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if exited() { return true }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return exited()
    }

    /// Closes the processes Steam tracks for the app (politely, then forced), then any process left
    /// in the game's install folder. Steam itself is never closed. Wine's taskkill stops at the first
    /// PID it cannot close (a launcher without windows), so each PID gets its own call, the most
    /// recently started (the game itself, before its launcher) first. The quit is done only when
    /// Steam has also taken the app off its running list; a polite close that ends the game but not
    /// its launcher escalates to the forced close.
    private func quitGame(logOffset: UInt64) async {
        let tracked = trackedWindowsPIDs(since: logOffset).reversed()
        if !tracked.isEmpty {
            for pid in tracked { await taskkill([pid], force: false) }
            if await waitForGameExit(since: logOffset, seconds: 20) { return }
            for pid in tracked { await taskkill([pid], force: true) }
            if await waitForGameExit(since: logOffset, seconds: 10) { return }
        }
        for process in GameProcesses.matching(prefix: installPrefix) {
            log("  killing leftover game process \(process.pid)")
            kill(process.pid, SIGKILL)
        }
        if !(await waitForGameExit(since: logOffset, seconds: 10)) && appListedAsRunning(since: logOffset) {
            log("  Steam still lists the game as running after closing every process it tracked")
        }
    }

    // MARK: Restore

    private func restoreOverride() {
        do {
            try PerGameSettings.store(originalOverride, for: gameKey, bottle: bottleName,
                                      manager: bottleManager, paths: paths)
        } catch {
            CLIOutput.printStderr("Could not restore the per-game override for \(gameKey): \(error.localizedDescription)")
        }
    }

    /// Restores the override and exits on SIGINT or SIGTERM.
    private func installSignalRestore() -> DispatchSourceGroup {
        let group = DispatchSourceGroup()
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler { [self] in
                CLIOutput.printStderr("Interrupted: restoring the per-game override and stopping.")
                restoreOverride()
                Darwin.exit(130)
            }
            source.resume()
            group.sources.append(source)
        }
        return group
    }

    // MARK: Summary

    static func summarize(_ results: [BenchRunResult]) -> BenchVariantSummary? {
        let stats = results.compactMap(\.stats)
        guard !stats.isEmpty else { return nil }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
        let fps = stats.map(\.averageFPS)
        let fpsMean = mean(fps)
        let variance = fps.count > 1 ? fps.map { ($0 - fpsMean) * ($0 - fpsMean) }.reduce(0, +) / Double(fps.count - 1) : 0
        let cpu = results.compactMap(\.cpuPercent)
        return BenchVariantSummary(
            runs: stats.count, averageFPSMean: fpsMean, averageFPSStdDev: variance.squareRoot(),
            averageFPSMin: fps.min() ?? 0, averageFPSMax: fps.max() ?? 0,
            low1PercentFPSMean: mean(stats.map(\.low1PercentFPS)),
            low01PercentFPSMean: mean(stats.map(\.low01PercentFPS)),
            frameTimeP50MsMean: mean(stats.map(\.frameTimeP50Ms)),
            frameTimeP95MsMean: mean(stats.map(\.frameTimeP95Ms)),
            frameTimeP99MsMean: mean(stats.map(\.frameTimeP99Ms)),
            cpuPercentMean: cpu.isEmpty ? nil : mean(cpu)
        )
    }

    static func machineInfo() -> [String: String] {
        func sysctlString(_ name: String) -> String {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
            var buffer = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return [
            "model": sysctlString("hw.model"),
            "cpu": sysctlString("machdep.cpu.brand_string"),
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
        ]
    }

    static func printSummary(_ report: BenchReport) {
        print("\(report.game) (\(report.appID)), bottle '\(report.bottle)': warm-up \(Int(report.warmupSeconds)) s, \(Int(report.durationSeconds)) s sampled per run")
        for variant in report.variants {
            let settings = variant.settings.isEmpty ? "current settings"
                : variant.settings.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            print("\n\(variant.name) (\(settings))")
            for run in variant.runs {
                if let stats = run.stats {
                    print(String(format: "  run %d: %6.1f FPS  1%% %6.1f  0.1%% %6.1f  p50 %5.2f  p95 %5.2f  p99 %5.2f ms  CPU %5.0f%%  %@",
                                 run.run, stats.averageFPS, stats.low1PercentFPS, stats.low01PercentFPS,
                                 stats.frameTimeP50Ms, stats.frameTimeP95Ms, stats.frameTimeP99Ms,
                                 run.cpuPercent ?? 0, run.process ?? "?"))
                } else {
                    print("  run \(run.run): failed: \(run.error ?? "unknown")")
                }
            }
            if let summary = variant.summary {
                print(String(format: "  mean %.1f FPS (sd %.1f, %.1f-%.1f), 1%% low %.1f, p99 %.2f ms over %d runs",
                             summary.averageFPSMean, summary.averageFPSStdDev, summary.averageFPSMin,
                             summary.averageFPSMax, summary.low1PercentFPSMean, summary.frameTimeP99MsMean, summary.runs))
            }
        }
        if let path = report.reportPath { print("\nReport: \(path)") }
    }
}

/// Keeps dispatch signal sources alive for the session.
final class DispatchSourceGroup {
    var sources: [DispatchSourceSignal] = []

    func cancel() {
        sources.forEach { $0.cancel() }
        signal(SIGINT, SIG_DFL)
        signal(SIGTERM, SIG_DFL)
    }
}
