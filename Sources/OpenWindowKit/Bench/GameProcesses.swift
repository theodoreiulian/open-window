import CoreGraphics
import Darwin
import Foundation

/// Host-side view of Wine processes, for benchmarks. Wine rewrites a process's argv to its Windows
/// command line, so `ps` shows `C:\...\Game.exe`; that is how a game's processes are recognised.
public enum GameProcesses {
    public struct Process: Sendable, Equatable {
        public let pid: Int32
        public let command: String
    }

    public struct Window: Sendable, Equatable {
        public let windowID: UInt32
        public let pid: Int32
        public let width: Int
        public let height: Int
        public let onScreen: Bool
    }

    /// All processes with their command lines (`ps -axo pid=,command=`).
    public static func all() -> [Process] {
        let task = Foundation.Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,command="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let trimmed = line.drop(while: { $0 == " " })
            guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else { return nil }
            return Process(pid: pid, command: String(trimmed[trimmed.index(after: space)...]))
        }
    }

    /// Processes whose Windows command line starts with `prefix` (case-insensitive), such as
    /// `C:\Program Files (x86)\Steam\steamapps\common\Steep\`. A leading quote is ignored.
    public static func matching(prefix: String, in processes: [Process] = all()) -> [Process] {
        let wanted = prefix.lowercased()
        return processes.filter { process in
            var command = process.command.lowercased()
            if command.hasPrefix("\"") { command.removeFirst() }
            return command.hasPrefix(wanted)
        }
    }

    /// Processes that look like a running Steam game: a Windows command line inside some
    /// `steamapps\common\` folder.
    public static func runningSteamGames(in processes: [Process] = all()) -> [Process] {
        processes.filter { $0.command.lowercased().contains("\\steamapps\\common\\") && $0.command.contains(":\\") }
    }

    /// Windows (any layer) owned by `pids`, largest first.
    public static func windows(ownedBy pids: Set<Int32>) -> [Window] {
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let windows = list.compactMap { info -> Window? in
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pids.contains(pid),
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any] else {
                return nil
            }
            let width = (bounds["Width"] as? NSNumber)?.intValue ?? 0
            let height = (bounds["Height"] as? NSNumber)?.intValue ?? 0
            let onScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            return Window(windowID: id, pid: pid, width: width, height: height, onScreen: onScreen)
        }
        return windows.sorted { $0.width * $0.height > $1.width * $1.height }
    }

    /// User plus system CPU time of `pid` in nanoseconds, or nil if the process is gone.
    /// `proc_pid_rusage` reports Mach time units, converted with this (native) process's timebase.
    public static func cpuTimeNanoseconds(pid: Int32) -> UInt64? {
        var usage = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard status == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = usage.ri_user_time + usage.ri_system_time
        return ticks * UInt64(timebase.numer) / UInt64(max(timebase.denom, 1))
    }

    /// Whether `pid` has a file open under `directory` (lsof), the way a Wine process of a bottle
    /// keeps files of its prefix open. `ps` cannot show a Wine process's WINEPREFIX.
    public static func process(_ pid: Int32, hasFilesUnder directory: URL) -> Bool {
        let task = Foundation.Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-a", "-p", String(pid), "-Fn"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let prefix = "n" + directory.standardizedFileURL.path + "/"
        return String(decoding: data, as: UTF8.self).split(separator: "\n").contains { $0.hasPrefix(prefix) }
    }

    /// Whether the login session's screen is locked (CGSessionCopyCurrentDictionary).
    public static func screenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// Monotonic clock shared with the runtime hook's frame log (CLOCK_UPTIME_RAW, nanoseconds).
    public static func uptimeNanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    /// One thread of a process: its id, Mach scheduling priority (31 for default QoS, 37
    /// user-initiated, 47 user-interactive, 20 utility, 4 background), current priority and
    /// user plus system CPU time in nanoseconds.
    public struct ThreadSample: Codable, Sendable, Equatable {
        public let threadID: UInt64
        public let priority: Int32
        public let currentPriority: Int32
        public let cpuNanoseconds: UInt64
    }

    /// The threads of `pid` (`proc_pidinfo` thread info, no root needed for one's own processes).
    public static func threads(pid: Int32) -> [ThreadSample] {
        var ids = [UInt64](repeating: 0, count: 1024)
        let bytes = ids.withUnsafeMutableBytes { buffer in
            proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard bytes > 0 else { return [] }
        let count = min(Int(bytes) / MemoryLayout<UInt64>.size, ids.count)
        return ids.prefix(count).compactMap { id -> ThreadSample? in
            var info = proc_threadinfo()
            let size = Int32(MemoryLayout<proc_threadinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, id, &info, size) == size else { return nil }
            return ThreadSample(threadID: id, priority: info.pth_priority, currentPriority: info.pth_curpri,
                                cpuNanoseconds: info.pth_user_time + info.pth_system_time)
        }
    }
}
