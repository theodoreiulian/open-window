import Darwin
import Dispatch
import Foundation

/// Metadata describing a launched Wine process.
public struct TrackedProcess: Codable, Sendable, Equatable {
    public let pid: Int32
    public let bottleName: String
    public let executable: String
    public let logFileURL: URL
    public let startedAt: Date

    public init(
        pid: Int32,
        bottleName: String,
        executable: String,
        logFileURL: URL,
        startedAt: Date = Date()
    ) {
        self.pid = pid
        self.bottleName = bottleName
        self.executable = executable
        self.logFileURL = logFileURL
        self.startedAt = startedAt
    }
}

/// Exit summary returned by `WineProcessManager.runAndWait`.
public struct ProcessExitResult: Sendable, Equatable {
    public let pid: Int32
    public let terminationStatus: Int32
    public let logFileURL: URL

    public init(pid: Int32, terminationStatus: Int32, logFileURL: URL) {
        self.pid = pid
        self.terminationStatus = terminationStatus
        self.logFileURL = logFileURL
    }
}

/// Thread-safe, footprint-checked log writer that rotates `.log` -> `.log.1` when exceeding `maxBytes`.
public final class SizeCappedLogWriter: @unchecked Sendable {
    public let logFileURL: URL
    public let maxBytes: UInt64

    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var currentSize: UInt64 = 0
    private var isClosed = false

    public init(
        logFileURL: URL,
        paths: OpenWindowPaths = .live,
        maxBytes: UInt64 = 10 * 1024 * 1024
    ) throws {
        try paths.assertContainedInFootprint(logFileURL)
        let parentDir = logFileURL.deletingLastPathComponent()
        try paths.ensureDirectoryExists(parentDir)

        let fm = FileManager.default
        if !fm.fileExists(atPath: logFileURL.path) {
            guard fm.createFile(atPath: logFileURL.path, contents: nil) else {
                throw OpenWindowError.ioError(
                    operation: "createFile",
                    path: logFileURL.path,
                    underlying: "Unable to create log file."
                )
            }
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: logFileURL)
            self.currentSize = try handle.seekToEnd()
        } catch {
            throw OpenWindowError.ioError(
                operation: "openLog",
                path: logFileURL.path,
                underlying: error.localizedDescription
            )
        }

        self.logFileURL = logFileURL
        self.maxBytes = maxBytes
        self.fileHandle = handle
    }

    public func write(_ string: String) {
        guard !string.isEmpty else { return }
        let redacted = WineProcessManager.redactCredentials(in: string)
        writeRedacted(Data(redacted.utf8))
    }

    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        writeRedacted(Self.redactLogData(data))
    }

    private func writeRedacted(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        guard !isClosed, maxBytes > 0 else { return }

        var payload = data
        if UInt64(payload.count) > maxBytes {
            payload = payload.suffix(Int(clamping: maxBytes))
            rotateLocked()
        } else if currentSize + UInt64(payload.count) > maxBytes {
            rotateLocked()
        }

        do {
            try fileHandle?.write(contentsOf: payload)
            currentSize += UInt64(payload.count)
        } catch {
            // Keep process streaming non-fatal on transient write error.
        }
    }

    private static func redactLogData(_ data: Data) -> Data {
        if let text = String(data: data, encoding: .utf8) {
            let redacted = WineProcessManager.redactCredentials(in: text)
            return Data(redacted.utf8)
        }
        // Fallback for non-UTF8 bytes: redact only if lossy decoding reveals a credential pattern.
        let lossyText = String(decoding: data, as: UTF8.self)
        let redacted = WineProcessManager.redactCredentials(in: lossyText)
        if redacted != lossyText {
            return Data(redacted.utf8)
        }
        return data
    }

    public func close() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        let handle = fileHandle
        fileHandle = nil
        lock.unlock()

        try? handle?.close()
    }

    private func rotateLocked() {
        try? fileHandle?.close()
        fileHandle = nil

        let fm = FileManager.default
        let rotatedURL = URL(fileURLWithPath: logFileURL.path + ".1", isDirectory: false)
        if fm.fileExists(atPath: rotatedURL.path) {
            try? fm.removeItem(at: rotatedURL)
        }
        if fm.fileExists(atPath: logFileURL.path), currentSize > 0 {
            try? fm.moveItem(at: logFileURL, to: rotatedURL)
        }
        _ = fm.createFile(atPath: logFileURL.path, contents: nil)
        fileHandle = try? FileHandle(forWritingTo: logFileURL)
        _ = try? fileHandle?.seekToEnd()
        currentSize = 0
    }

    deinit {
        close()
    }
}

/// Manages spawning, tracking, logging, and terminating Wine processes per bottle.
public actor WineProcessManager {
    public let paths: OpenWindowPaths
    public let maxLogBytes: UInt64
    public let bundleURL: URL

    private var trackedByBottle: [String: [Int32: TrackedProcess]] = [:]
    private var activeBoxesByPID: [Int32: ProcessBox] = [:]

    public init(
        paths: OpenWindowPaths = .live,
        maxLogBytes: UInt64 = 10 * 1024 * 1024,
        bundleURL: URL = Bundle.main.bundleURL
    ) {
        self.paths = paths
        self.maxLogBytes = maxLogBytes
        self.bundleURL = bundleURL
    }

    /// Launches a Windows process under the bottle's Wine runtime without waiting for exit.
    ///
    /// stdout and stderr are redirected directly to the bottle's log file descriptor so background
    /// processes continue logging after the launching CLI process exits.
    public func launch(
        bottle: BottleConfig,
        runtime: WineRuntime,
        executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String],
        logLabel: String = "wine"
    ) throws -> TrackedProcess {
        try AppTranslocation.assertNotTranslocated(bundleURL: bundleURL)

        let validBottle = try OpenWindowPaths.validateComponentName(bottle.name)
        let validLabel = try OpenWindowPaths.validateComponentName(logLabel)
        let logFileURL = try paths.bottleLogFile(named: validBottle, label: validLabel)

        try paths.assertContainedInFootprint(logFileURL)
        try paths.ensureDirectoryExists(logFileURL.deletingLastPathComponent())

        let process = try makeConfiguredProcess(
            bottleName: validBottle,
            runtime: runtime,
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment
        )
        let box = ProcessBox(process)

        rotateDetachedLogIfNeeded(at: logFileURL)

        let fd = Darwin.open(logFileURL.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            let err = errno
            throw OpenWindowError.ioError(
                operation: "openLog",
                path: logFileURL.path,
                underlying: String(cString: strerror(err))
            )
        }
        let logHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)

        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle

        process.terminationHandler = { [weak self] finished in
            let exitedPID = finished.processIdentifier
            Task {
                await self?.handleProcessExit(bottleName: validBottle, pid: exitedPID)
            }
        }

        do {
            try process.run()
        } catch {
            try? logHandle.close()
            throw OpenWindowError.processLaunchFailed(
                executable: runtime.wineBinaryURL.path,
                reason: error.localizedDescription
            )
        }
        try? logHandle.close()

        let pid = process.processIdentifier
        let tracked = TrackedProcess(
            pid: pid,
            bottleName: validBottle,
            executable: executable,
            logFileURL: logFileURL,
            startedAt: Date()
        )
        registerProcess(tracked, box: box)
        return tracked
    }

    /// Launches a Windows process under the bottle's Wine runtime and awaits exit with cancellation support.
    public func runAndWait(
        bottle: BottleConfig,
        runtime: WineRuntime,
        executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String],
        logLabel: String = "wine"
    ) async throws -> ProcessExitResult {
        try AppTranslocation.assertNotTranslocated(bundleURL: bundleURL)
        try Task.checkCancellation()

        let validBottle = try OpenWindowPaths.validateComponentName(bottle.name)
        let validLabel = try OpenWindowPaths.validateComponentName(logLabel)
        let logFileURL = try paths.bottleLogFile(named: validBottle, label: validLabel)
        let writer = try SizeCappedLogWriter(logFileURL: logFileURL, paths: paths, maxBytes: maxLogBytes)

        let prepared = try prepareProcess(
            bottleName: validBottle,
            runtime: runtime,
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            writer: writer
        )
        let collector = prepared.collector
        let processBox = prepared.box

        let continuationGuard = ContinuationGuard()
        prepared.process.terminationHandler = { [weak self] finished in
            collector.finalize()
            let exitedPID = finished.processIdentifier
            let status = finished.terminationStatus
            continuationGuard.resumeOnce(with: .success(status))
            Task {
                await self?.handleProcessExit(bottleName: validBottle, pid: exitedPID)
            }
        }

        if Task.isCancelled {
            collector.finalize()
            throw OpenWindowError.cancelled
        }

        do {
            try prepared.process.run()
        } catch {
            collector.finalize()
            throw OpenWindowError.processLaunchFailed(
                executable: runtime.wineBinaryURL.path,
                reason: error.localizedDescription
            )
        }

        let pid = prepared.process.processIdentifier
        let tracked = TrackedProcess(
            pid: pid,
            bottleName: validBottle,
            executable: executable,
            logFileURL: logFileURL,
            startedAt: Date()
        )
        registerProcess(tracked, box: processBox)

        do {
            let status = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                    continuationGuard.install(continuation)
                }
            } onCancel: {
                processBox.terminate()
                continuationGuard.resumeOnce(with: .failure(OpenWindowError.cancelled))
            }

            handleProcessExit(bottleName: validBottle, pid: pid)
            return ProcessExitResult(
                pid: pid,
                terminationStatus: status,
                logFileURL: logFileURL
            )
        } catch {
            handleProcessExit(bottleName: validBottle, pid: pid)
            throw error
        }
    }

    public func isRunning(bottle name: String) -> Bool {
        !runningPIDs(bottle: name).isEmpty
    }

    public func runningPIDs(bottle name: String) -> [Int32] {
        guard let validName = try? OpenWindowPaths.validateComponentName(name) else {
            return []
        }
        pruneDeadProcesses(for: validName)
        guard let map = trackedByBottle[validName] else {
            return []
        }
        return map.keys.sorted()
    }

    /// Stops all Wine processes for `bottle`: runs `wineserver -k` (when `runtime` is given), waits,
    /// then escalates to SIGTERM / SIGKILL and clears the bottle PID tracking file.
    public func kill(
        bottle name: String,
        runtime: WineRuntime?,
        timeout: Duration = .seconds(10)
    ) async throws {
        let validName = try OpenWindowPaths.validateComponentName(name)
        let bottleDir = try paths.bottleDirectory(named: validName)

        if let runtime {
            await runWineserverKill(
                runtime: runtime,
                bottleDirectory: bottleDir,
                waitBudget: min(timeout, .seconds(3))
            )
        }

        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if runningPIDs(bottle: validName).isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        let remainingAfterServerKill = runningPIDs(bottle: validName)
        if !remainingAfterServerKill.isEmpty {
            for pid in remainingAfterServerKill {
                _ = Darwin.kill(pid, SIGTERM)
            }
            let sigtermDeadline = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < sigtermDeadline {
                if runningPIDs(bottle: validName).isEmpty {
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }

        let remainingAfterTerm = runningPIDs(bottle: validName)
        for pid in remainingAfterTerm {
            _ = Darwin.kill(pid, SIGKILL)
        }

        clearTracking(for: validName)
    }

    /// Reads up to `maxLines` trailing lines from logs under the bottle's log directory.
    public func readLogs(bottle name: String, maxLines: Int = 200) throws -> String {
        let validName = try OpenWindowPaths.validateComponentName(name)
        guard maxLines > 0 else { return "" }

        let logsDir = try paths.bottleLogsDirectory(named: validName)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: logsDir.path, isDirectory: &isDir), isDir.boolValue else {
            return ""
        }

        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(
                at: logsDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw OpenWindowError.ioError(
                operation: "contentsOfDirectory",
                path: logsDir.path,
                underlying: error.localizedDescription
            )
        }

        let logFiles = entries
            .filter { $0.pathExtension.lowercased() == "log" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if lDate != rDate {
                    return lDate < rDate
                }
                return lhs.lastPathComponent < rhs.lastPathComponent
            }

        guard !logFiles.isEmpty else {
            return ""
        }

        var allLines: [String] = []
        let includeHeaders = logFiles.count > 1

        for fileURL in logFiles {
            guard let data = try? Data(contentsOf: fileURL) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            var fileLines = text.components(separatedBy: "\n")
            if fileLines.last == "" {
                fileLines.removeLast()
            }
            guard !fileLines.isEmpty else { continue }
            if includeHeaders {
                allLines.append("==> \(fileURL.lastPathComponent) <==")
            }
            allLines.append(contentsOf: fileLines)
        }

        if allLines.isEmpty {
            return ""
        }

        return Self.redactCredentials(in: allLines.suffix(maxLines).joined(separator: "\n"))
    }

    /// Redacts common Steam and Wine credential patterns (key/value secrets, Bearer tokens, and CLI login passwords).
    public static func redactCredentials(in text: String) -> String {
        guard !text.isEmpty else { return text }

        var output = text
        for rule in redactionRules {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = rule.regex.stringByReplacingMatches(
                in: output,
                options: [],
                range: range,
                withTemplate: rule.replacement
            )
        }
        return output
    }

    private struct RedactionRule: @unchecked Sendable {
        let regex: NSRegularExpression
        let replacement: String

        init?(pattern: String, options: NSRegularExpression.Options = [], replacement: String) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            self.regex = regex
            self.replacement = replacement
        }
    }

    private static let redactionRules: [RedactionRule] = {
        let secretKeys = "password|pass|refresh_token|access_token|steam_guard_code|auth_token"
        let keyPrefix = "(?<![A-Za-z0-9])(?:\(secretKeys))"
        let loginPrefix = #"(?:^|(?<=[\s"'=(\[,;]))[+-]login[ \t]+(?:"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|[^\s"']+)[ \t]+"#

        return [
            // Double-quoted key/value secrets (e.g., password="secret", "access_token": "tok")
            RedactionRule(
                pattern: #"(\#(keyPrefix)["']?[ \t]*[=:][ \t]*")(?:\\.|[^"\\\r\n])+(")"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]$2"
            ),
            // Single-quoted key/value secrets (e.g., password='secret', 'auth_token': 'tok')
            RedactionRule(
                pattern: #"(\#(keyPrefix)["']?[ \t]*[=:][ \t]*')(?:\\.|[^'\\\r\n])+(')"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]$2"
            ),
            // Truncated/unclosed quoted key/value secrets at end of line
            RedactionRule(
                pattern: #"(\#(keyPrefix)["']?[ \t]*[=:][ \t]*")(?:\\.|[^"\\\r\n])+(?=[\r\n]|$)"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]"
            ),
            RedactionRule(
                pattern: #"(\#(keyPrefix)["']?[ \t]*[=:][ \t]*')(?:\\.|[^'\\\r\n])+(?=[\r\n]|$)"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]"
            ),
            // Unquoted key/value secrets (e.g., password=secret, password = secret, auth_token: tok)
            RedactionRule(
                pattern: #"(\#(keyPrefix)(?:[ \t]*:[ \t]*|=|[ \t]+=[ \t]*))(?:\[REDACTED\][^\s"'&,;)}\]]*|[^\s"'&,;)}\]]+)"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]"
            ),
            // Bearer authorization tokens
            RedactionRule(
                pattern: #"((?<![A-Za-z0-9])bearer[ \t]+)(?:\[REDACTED\][^\s"'&,;)}\]]*|[^\s"'&,;)}\]]+)"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]"
            ),
            // CLI login invocations (+login <user> <password> or -login <user> <password>)
            RedactionRule(
                pattern: #"(\#(loginPrefix))"(?:\\.|[^"\\\r\n])+(")"#,
                options: [.caseInsensitive],
                replacement: "$1\"[REDACTED]$2"
            ),
            RedactionRule(
                pattern: #"(\#(loginPrefix))'(?:\\.|[^'\\\r\n])+(')"#,
                options: [.caseInsensitive],
                replacement: "$1'[REDACTED]$2"
            ),
            RedactionRule(
                pattern: #"(\#(loginPrefix)")(?:\\.|[^"\\\r\n])+(?=[\r\n]|$)"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]"
            ),
            RedactionRule(
                pattern: #"(\#(loginPrefix)')(?:\\.|[^'\\\r\n])+(?=[\r\n]|$)"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]"
            ),
            RedactionRule(
                pattern: #"(\#(loginPrefix))[^\s"']+"#,
                options: [.caseInsensitive],
                replacement: "$1[REDACTED]"
            )
        ].compactMap { $0 }
    }()

    // MARK: - Private Helpers

    private struct PreparedProcess {
        let process: Process
        let box: ProcessBox
        let collector: PipeLogCollector
    }

    private func makeConfiguredProcess(
        bottleName: String,
        runtime: WineRuntime,
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String]
    ) throws -> Process {
        let wineBinary = runtime.wineBinaryURL
        guard FileManager.default.fileExists(atPath: wineBinary.path) else {
            throw OpenWindowError.processLaunchFailed(
                executable: wineBinary.path,
                reason: "Wine binary does not exist."
            )
        }

        try ensureLaunchDirectories(in: environment)

        let process = Process()
        process.executableURL = wineBinary
        process.arguments = [executable] + arguments
        process.environment = environment.filter { !$0.key.hasPrefix("DYLD_") }

        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        } else if let bottleDir = try? paths.bottleDirectory(named: bottleName),
                  FileManager.default.fileExists(atPath: bottleDir.path) {
            process.currentDirectoryURL = bottleDir
        }

        return process
    }

    /// Creates the cache and log directories the environment names (`WineEnvironment.launchDirectoryVariables`).
    /// Values that are not absolute paths (`DXVK_LOG_PATH=none`) or that point outside the §3 footprint
    /// (explicit user overrides) are left alone.
    private func ensureLaunchDirectories(in environment: [String: String]) throws {
        for key in WineEnvironment.launchDirectoryVariables {
            guard let value = environment[key], value.hasPrefix("/") else { continue }
            let url = URL(fileURLWithPath: value, isDirectory: true)
            guard (try? paths.assertContainedInFootprint(url)) != nil else { continue }
            try paths.ensureDirectoryExists(url)
        }
    }

    private func rotateDetachedLogIfNeeded(at logFileURL: URL) {
        guard maxLogBytes > 0 else { return }
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: logFileURL.path),
              let existingSize = (attributes[.size] as? NSNumber)?.uint64Value,
              existingSize >= maxLogBytes
        else {
            return
        }

        let rotatedURL = logFileURL.appendingPathExtension("1")
        if fm.fileExists(atPath: rotatedURL.path) {
            try? fm.removeItem(at: rotatedURL)
        }
        try? fm.moveItem(at: logFileURL, to: rotatedURL)
    }

    private func prepareProcess(
        bottleName: String,
        runtime: WineRuntime,
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        writer: SizeCappedLogWriter
    ) throws -> PreparedProcess {
        let process: Process
        do {
            process = try makeConfiguredProcess(
                bottleName: bottleName,
                runtime: runtime,
                executable: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment
            )
        } catch {
            writer.close()
            throw error
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        let collector = PipeLogCollector(
            stdoutHandle: stdoutHandle,
            stderrHandle: stderrHandle,
            writer: writer
        )
        collector.startStreaming()

        return PreparedProcess(
            process: process,
            box: ProcessBox(process),
            collector: collector
        )
    }

    private func registerProcess(_ tracked: TrackedProcess, box: ProcessBox) {
        var map = trackedByBottle[tracked.bottleName] ?? [:]
        map[tracked.pid] = tracked
        trackedByBottle[tracked.bottleName] = map
        activeBoxesByPID[tracked.pid] = box
        persistPIDs(for: tracked.bottleName)
    }

    private func handleProcessExit(bottleName: String, pid: Int32) {
        activeBoxesByPID.removeValue(forKey: pid)
        if var map = trackedByBottle[bottleName] {
            map.removeValue(forKey: pid)
            if map.isEmpty {
                trackedByBottle.removeValue(forKey: bottleName)
            } else {
                trackedByBottle[bottleName] = map
            }
        }
        persistPIDs(for: bottleName)
    }

    private func clearTracking(for bottleName: String) {
        if let map = trackedByBottle.removeValue(forKey: bottleName) {
            for pid in map.keys {
                activeBoxesByPID.removeValue(forKey: pid)
            }
        }
        if let pidsFile = try? paths.bottlePIDsFile(named: bottleName),
           FileManager.default.fileExists(atPath: pidsFile.path) {
            try? FileManager.default.removeItem(at: pidsFile)
        }
    }

    private func pruneDeadProcesses(for bottleName: String) {
        var merged = trackedByBottle[bottleName] ?? [:]
        if let pidsFile = try? paths.bottlePIDsFile(named: bottleName),
           let data = try? Data(contentsOf: pidsFile),
           let diskTracked = try? JSONDecoder().decode([TrackedProcess].self, from: data) {
            for item in diskTracked where merged[item.pid] == nil {
                merged[item.pid] = item
            }
        }

        var changed = false
        for pid in Array(merged.keys) {
            let alive: Bool
            if let box = activeBoxesByPID[pid] {
                alive = box.isRunning
            } else {
                alive = Self.isProcessAlive(pid)
            }
            if !alive {
                merged.removeValue(forKey: pid)
                activeBoxesByPID.removeValue(forKey: pid)
                changed = true
            }
        }

        if merged.isEmpty {
            trackedByBottle.removeValue(forKey: bottleName)
        } else {
            trackedByBottle[bottleName] = merged
        }
        if changed {
            persistPIDs(for: bottleName)
        }
    }

    private func persistPIDs(for bottleName: String) {
        guard let pidsFile = try? paths.bottlePIDsFile(named: bottleName),
              (try? paths.assertContainedInFootprint(pidsFile)) != nil
        else {
            return
        }

        let entries = trackedByBottle[bottleName].map { Array($0.values).sorted(by: { $0.pid < $1.pid }) } ?? []
        let fm = FileManager.default
        if entries.isEmpty {
            if fm.fileExists(atPath: pidsFile.path) {
                try? fm.removeItem(at: pidsFile)
            }
            return
        }

        try? paths.ensureDirectoryExists(pidsFile.deletingLastPathComponent())
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: pidsFile, options: [.atomic])
        }
    }

    private func runWineserverKill(
        runtime: WineRuntime,
        bottleDirectory: URL,
        waitBudget: Duration
    ) async {
        let serverURL = runtime.wineserverBinaryURL
        guard FileManager.default.fileExists(atPath: serverURL.path) else {
            return
        }

        let msync = Self.readBottleMsync(in: bottleDirectory)
        let environment: [String: String] = [
            "HOME": paths.homeDirectory.path,
            "PATH": "\(runtime.binURL.path):/usr/bin:/bin",
            "WINEPREFIX": bottleDirectory.path,
            "WINESERVER": serverURL.path,
            "WINEMSYNC": msync ? "1" : "0",
            "WINEDEBUG": "-all"
        ]

        let deadline = ContinuousClock.now + waitBudget
        let killLaunched = await runWineserverCommand(
            serverURL: serverURL,
            arguments: ["-k"],
            environment: environment,
            waitBudget: waitBudget
        )
        guard killLaunched else {
            return
        }

        let remaining = deadline - ContinuousClock.now
        if remaining > .zero {
            _ = await runWineserverCommand(
                serverURL: serverURL,
                arguments: ["-w"],
                environment: environment,
                waitBudget: remaining
            )
        }
    }

    private func runWineserverCommand(
        serverURL: URL,
        arguments: [String],
        environment: [String: String],
        waitBudget: Duration
    ) async -> Bool {
        let process = Process()
        process.executableURL = serverURL
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let box = ProcessBox(process)
        let guardObj = ContinuationGuard()
        process.terminationHandler = { finished in
            guardObj.resumeOnce(with: .success(finished.terminationStatus))
        }

        do {
            try process.run()
        } catch {
            return false
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
                    guardObj.install(cont)
                }
            }
            group.addTask {
                try? await Task.sleep(for: waitBudget)
                box.terminate()
                guardObj.resumeOnce(with: .success(-1))
            }
            _ = await group.next()
            group.cancelAll()
        }

        return true
    }

    private static func readBottleMsync(in bottleDirectory: URL) -> Bool {
        let configURL = bottleDirectory.appendingPathComponent("bottle.json", isDirectory: false)
        guard let data = try? Data(contentsOf: configURL) else {
            return true
        }
        struct BottleMsyncOnly: Decodable {
            let msync: Bool?
        }
        return (try? JSONDecoder().decode(BottleMsyncOnly.self, from: data))?.msync ?? true
    }

    private static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        let rc = Darwin.kill(pid, 0)
        if rc != 0 && errno != EPERM {
            return false
        }

        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let sysctlRC = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        if sysctlRC == 0 && size > 0 {
            return info.kp_proc.p_stat != SZOMB
        }
        return rc == 0 || errno == EPERM
    }
}

/// Thread-safe pipe reader and log writer lifecycle coordinator for Swift 6 strict concurrency.
private final class PipeLogCollector: @unchecked Sendable {
    private static let maxBufferedLineBytes = 64 * 1024
    private static let readChunkSize = 16 * 1024

    private let ioQueue = DispatchQueue(label: "dev.openwindow.WineProcess.PipeLogCollector")
    private let stdoutHandle: FileHandle
    private let stderrHandle: FileHandle
    private let writer: SizeCappedLogWriter
    private var stdoutSource: (any DispatchSourceRead)?
    private var stderrSource: (any DispatchSourceRead)?
    private var stdoutEOF = false
    private var stderrEOF = false
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var started = false
    private var finalized = false
    private var writerClosed = false

    init(stdoutHandle: FileHandle, stderrHandle: FileHandle, writer: SizeCappedLogWriter) {
        self.stdoutHandle = stdoutHandle
        self.stderrHandle = stderrHandle
        self.writer = writer
    }

    func startStreaming() {
        ioQueue.sync {
            guard !finalized, !started else { return }
            started = true
            let outSource = makeReadSource(for: stdoutHandle, isStdout: true)
            let errSource = makeReadSource(for: stderrHandle, isStdout: false)
            stdoutSource = outSource
            stderrSource = errSource
            outSource.resume()
            errSource.resume()
        }
    }

    func finalize() {
        ioQueue.sync {
            guard !finalized else { return }
            finalized = true

            if !stdoutEOF {
                drainAvailable(from: stdoutHandle, isStdout: true)
                stdoutEOF = true
            }
            if !stderrEOF {
                drainAvailable(from: stderrHandle, isStdout: false)
                stderrEOF = true
            }

            if !stdoutBuffer.isEmpty {
                writer.write(stdoutBuffer)
                stdoutBuffer.removeAll(keepingCapacity: false)
            }
            if !stderrBuffer.isEmpty {
                writer.write(stderrBuffer)
                stderrBuffer.removeAll(keepingCapacity: false)
            }

            writerClosed = true
            writer.close()

            if let outSource = stdoutSource {
                stdoutSource = nil
                outSource.cancel()
            } else if !started {
                try? stdoutHandle.close()
            }

            if let errSource = stderrSource {
                stderrSource = nil
                errSource.cancel()
            } else if !started {
                try? stderrHandle.close()
            }
        }
    }

    private func makeReadSource(for handle: FileHandle, isStdout: Bool) -> any DispatchSourceRead {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.handleReadable(from: handle, isStdout: isStdout)
        }
        source.setCancelHandler {
            try? handle.close()
        }
        return source
    }

    private func handleReadable(from handle: FileHandle, isStdout: Bool) {
        guard !writerClosed, !(isStdout ? stdoutEOF : stderrEOF) else { return }
        let hitEOF = drainAvailable(from: handle, isStdout: isStdout)
        if hitEOF {
            if isStdout {
                stdoutEOF = true
                let src = stdoutSource
                stdoutSource = nil
                src?.cancel()
            } else {
                stderrEOF = true
                let src = stderrSource
                stderrSource = nil
                src?.cancel()
            }
        }
    }

    /// Reads all currently available bytes from a non-blocking pipe file descriptor.
    /// Returns `true` if EOF or unrecoverable read error was reached.
    @discardableResult
    private func drainAvailable(from handle: FileHandle, isStdout: Bool) -> Bool {
        let fd = handle.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: Self.readChunkSize)

        while true {
            let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return -1 }
                return Darwin.read(fd, base, rawBuffer.count)
            }

            if bytesRead > 0 {
                appendStreamData(Data(chunk.prefix(bytesRead)), isStdout: isStdout)
                continue
            }

            if bytesRead == 0 {
                return true
            }

            let err = errno
            if err == EINTR {
                continue
            }
            if err == EAGAIN || err == EWOULDBLOCK {
                return false
            }
            return true
        }
    }

    private func appendStreamData(_ data: Data, isStdout: Bool) {
        guard !data.isEmpty, !writerClosed else { return }

        let flushChunk: Data?
        if isStdout {
            stdoutBuffer.append(data)
            flushChunk = Self.drainCompleteLines(from: &stdoutBuffer)
        } else {
            stderrBuffer.append(data)
            flushChunk = Self.drainCompleteLines(from: &stderrBuffer)
        }

        if let flushChunk, !flushChunk.isEmpty {
            writer.write(flushChunk)
        }
    }

    private static func drainCompleteLines(from buffer: inout Data) -> Data? {
        guard !buffer.isEmpty else { return nil }
        if let lastNewlineIndex = buffer.lastIndex(of: 0x0A) {
            let splitEnd = buffer.index(after: lastNewlineIndex)
            let chunk = Data(buffer.prefix(upTo: splitEnd))
            buffer.removeSubrange(buffer.startIndex..<splitEnd)
            return chunk
        }
        if buffer.count >= maxBufferedLineBytes {
            let chunk = buffer
            buffer.removeAll(keepingCapacity: true)
            return chunk
        }
        return nil
    }
}

/// Thread-safe `Foundation.Process` wrapper for Swift 6 strict concurrency.
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process

    init(_ process: Process) {
        self.process = process
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process.isRunning
    }

    func terminate() {
        lock.lock()
        let running = process.isRunning
        lock.unlock()
        if running {
            process.terminate()
        }
    }
}

/// Thread-safe one-shot `CheckedContinuation` guard ensuring at-most-once resumption.
private final class ContinuationGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var completedResult: Result<Int32, Error>?

    func install(_ continuation: CheckedContinuation<Int32, Error>) {
        lock.lock()
        if let result = completedResult {
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func resumeOnce(with result: Result<Int32, Error>) {
        lock.lock()
        guard completedResult == nil else {
            lock.unlock()
            return
        }
        completedResult = result
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}
