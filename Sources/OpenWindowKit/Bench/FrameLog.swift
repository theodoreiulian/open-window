import Foundation

/// Frame-time statistics over one measurement window.
public struct FrameStatistics: Codable, Sendable, Equatable {
    /// Frame intervals measured.
    public let frames: Int
    /// Time from the first to the last frame in the window.
    public let seconds: Double
    public let averageFPS: Double
    /// 1000 / mean of the slowest 1% of frame times (at least one frame).
    public let low1PercentFPS: Double
    /// 1000 / mean of the slowest 0.1% of frame times (at least one frame).
    public let low01PercentFPS: Double
    public let frameTimeP50Ms: Double
    public let frameTimeP95Ms: Double
    public let frameTimeP99Ms: Double
    public let frameTimeMaxMs: Double

    /// Statistics of consecutive intervals between `timestamps` (nanoseconds). Needs two timestamps.
    public static func compute(timestamps: [UInt64]) -> FrameStatistics? {
        let sorted = timestamps.sorted()
        guard sorted.count >= 2, let first = sorted.first, let last = sorted.last, last > first else { return nil }
        var intervals: [Double] = []
        intervals.reserveCapacity(sorted.count - 1)
        for index in 1..<sorted.count {
            intervals.append(Double(sorted[index] - sorted[index - 1]) / 1_000_000)
        }
        let ascending = intervals.sorted()
        let seconds = Double(last - first) / 1_000_000_000

        func percentile(_ fraction: Double) -> Double {
            let rank = Int((fraction * Double(ascending.count)).rounded(.up))
            return ascending[min(max(rank, 1), ascending.count) - 1]
        }
        func low(_ fraction: Double) -> Double {
            let count = max(1, Int(Double(ascending.count) * fraction))
            let slowest = ascending.suffix(count)
            let mean = slowest.reduce(0, +) / Double(slowest.count)
            return mean > 0 ? 1000 / mean : 0
        }

        return FrameStatistics(
            frames: intervals.count,
            seconds: seconds,
            averageFPS: Double(intervals.count) / seconds,
            low1PercentFPS: low(0.01),
            low01PercentFPS: low(0.001),
            frameTimeP50Ms: percentile(0.50),
            frameTimeP95Ms: percentile(0.95),
            frameTimeP99Ms: percentile(0.99),
            frameTimeMaxMs: ascending.last ?? 0
        )
    }
}

/// Lines the runtime hook writes when `OPENWINDOW_FRAME_LOG` is set (runtime/BACKENDS.md):
/// a `# openwindow frame log 1 pid=<pid> image=<exe> ...` header, then
/// `<CLOCK_UPTIME_RAW ns> <layer address hex>` per `-[CAMetalLayer nextDrawable]`.
public struct FrameLog: Sendable, Equatable {
    public let pid: Int32
    public let image: String
    /// Timestamps (ns) per CAMetalLayer address.
    public let layers: [UInt64: [UInt64]]

    public static let environmentVariable = "OPENWINDOW_FRAME_LOG"

    public init(pid: Int32, image: String, layers: [UInt64: [UInt64]]) {
        self.pid = pid
        self.image = image
        self.layers = layers
    }

    public static func parse(_ text: String, fallbackPID: Int32 = 0) -> FrameLog {
        var pid = fallbackPID
        var image = ""
        var layers: [UInt64: [UInt64]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#") {
                for field in line.split(separator: " ") {
                    if field.hasPrefix("pid="), let value = Int32(field.dropFirst(4)) { pid = value }
                    if field.hasPrefix("image=") { image = String(field.dropFirst(6)) }
                }
                continue
            }
            let parts = line.split(separator: " ")
            guard parts.count == 2, let time = UInt64(parts[0]), let layer = UInt64(parts[1], radix: 16) else {
                continue
            }
            layers[layer, default: []].append(time)
        }
        return FrameLog(pid: pid, image: image, layers: layers)
    }

    /// Reads every `frames-<pid>.log` in `directory`.
    public static func readAll(in directory: URL) -> [FrameLog] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted().compactMap { name -> FrameLog? in
            guard name.hasPrefix("frames-"), name.hasSuffix(".log"),
                  let text = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) else {
                return nil
            }
            let pid = Int32(name.dropFirst("frames-".count).dropLast(".log".count)) ?? 0
            return parse(text, fallbackPID: pid)
        }
    }

    /// The process and layer that presented the most frames within `[start, end]`, and those timestamps.
    public static func busiestLayer(
        in logs: [FrameLog],
        from start: UInt64,
        to end: UInt64
    ) -> (log: FrameLog, layer: UInt64, timestamps: [UInt64])? {
        var best: (log: FrameLog, layer: UInt64, timestamps: [UInt64])?
        for log in logs {
            for (layer, times) in log.layers {
                let inWindow = times.filter { $0 >= start && $0 <= end }
                if inWindow.count > (best?.timestamps.count ?? 0) {
                    best = (log, layer, inWindow)
                }
            }
        }
        return best
    }
}

/// A benchmark variant: a name and per-game settings applied for its runs.
public struct BenchVariant: Sendable, Equatable {
    public let name: String
    public let settings: [(key: PerGameSettingKey, value: String)]

    public static func == (lhs: BenchVariant, rhs: BenchVariant) -> Bool {
        lhs.name == rhs.name && lhs.settings.map(\.key) == rhs.settings.map(\.key)
            && lhs.settings.map(\.value) == rhs.settings.map(\.value)
    }

    public init(name: String, settings: [(key: PerGameSettingKey, value: String)]) {
        self.name = name
        self.settings = settings
    }

    /// Parses `name`, `name=` or `name=KEY=VALUE,KEY=VALUE` (keys as in `ow game set`).
    public init(parsing raw: String) throws {
        let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let name = parts[0].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw OpenWindowError.invalidSettingValue(
                key: "--variant", value: raw, expected: "NAME or NAME=KEY=VALUE,... with a name of letters, digits, . _ -"
            )
        }
        var settings: [(key: PerGameSettingKey, value: String)] = []
        if parts.count == 2 {
            for item in parts[1].split(separator: ",", omittingEmptySubsequences: true) {
                let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else {
                    throw OpenWindowError.invalidSettingValue(key: "--variant", value: String(item), expected: "KEY=VALUE")
                }
                let key = try PerGameSettingKey(parsing: String(pair[0]))
                var probe = PerGameOverride()
                try PerGameSettings.apply(key, value: String(pair[1]), to: &probe)
                settings.append((key, String(pair[1])))
            }
        }
        self.name = name
        self.settings = settings
    }

    /// The settings as a dictionary for reports.
    public var settingsDescription: [String: String] {
        Dictionary(settings.map { ($0.key.description, $0.value) }, uniquingKeysWith: { _, last in last })
    }
}

/// Steam's `logs/gameprocess_log.txt`: which Windows processes Steam tracks for an app.
public enum SteamGameProcessLog {
    /// Windows PIDs from "AppID <id> adding PID <pid> as a tracked process" lines, in log order.
    /// Steam writes CRLF, and Swift treats "\r\n" as one Character, so lines split on any newline.
    public static func trackedPIDs(in text: String, appID: Int) -> [Int] {
        let marker = "AppID \(appID) adding PID "
        var pids: [Int] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let range = line.range(of: marker) else { continue }
            let digits = line[range.upperBound...].prefix { $0.isNumber }
            if let pid = Int(digits), !pids.contains(pid) { pids.append(pid) }
        }
        return pids
    }

    /// Whether Steam still lists the app as running at the end of `text`: it tracked a process for
    /// the app ("AppID <id> adding PID") and has not logged "Remove <id> from running list" since.
    /// Steam refuses to start an app it lists as running, so a launcher left behind (Ubisoft
    /// Connect's UbisoftGameLauncher.exe, which has no window and ignores a polite close) blocks
    /// every later launch.
    public static func isListedAsRunning(in text: String, appID: Int) -> Bool {
        let added = "AppID \(appID) adding PID "
        let removed = "Remove \(appID) from running list"
        var running = false
        for line in text.split(whereSeparator: \.isNewline) {
            if line.contains(added) {
                running = true
            } else if line.contains(removed) {
                running = false
            }
        }
        return running
    }
}
