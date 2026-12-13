import AppKit
import Foundation
import Observation
import OpenWindowKit

/// Primary sidebar navigation tabs.
enum SidebarTab: String, CaseIterable, Identifiable, Hashable {
    case library = "Library"
    case bottles = "Bottles"
    case settings = "Settings"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .library:
            return "square.grid.2x2"
        case .bottles:
            return "shippingbox"
        case .settings:
            return "gearshape"
        }
    }
}

/// Represents a long-running, potentially cancellable operation tracked by `AppModel`.
enum ActiveOperation: Equatable {
    case creatingBottle(name: String, message: String)
    case installingSteam(bottle: String, progress: SteamInstallProgress)
    case deletingBottle(name: String)
    case uninstalling

    var title: String {
        switch self {
        case let .creatingBottle(name, _):
            return "Creating bottle '\(name)'"
        case let .installingSteam(bottle, _):
            return "Installing Steam in '\(bottle)'"
        case let .deletingBottle(name):
            return "Deleting bottle '\(name)'"
        case .uninstalling:
            return "Removing Open Window data"
        }
    }

    var isCancellable: Bool {
        switch self {
        case .creatingBottle, .installingSteam:
            return true
        case .deletingBottle, .uninstalling:
            return false
        }
    }
}

/// Parses and formats custom launch arguments entered as space- or comma-separated tokens.
enum LaunchArgumentParser {
    static func parse(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var activeQuote: Character = "\""

        for char in raw {
            if inQuotes {
                if char == activeQuote {
                    inQuotes = false
                } else {
                    current.append(char)
                }
                continue
            }

            if char == "\"" || char == "'" {
                inQuotes = true
                activeQuote = char
                continue
            }

            if char == "," || char.isWhitespace {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    result.append(trimmed)
                }
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(char)
            }
        }

        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty {
            result.append(trailing)
        }
        return result
    }

    static func format(_ arguments: [String]) -> String {
        arguments.map { arg in
            if arg.contains(where: { $0.isWhitespace || $0 == "," || $0 == "\"" }) {
                let escaped = arg.replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            }
            return arg
        }.joined(separator: " ")
    }
}

extension GraphicsBackend {
    var displayName: String {
        switch self {
        case .auto:
            return "Auto"
        case .d3dmetal:
            return "D3DMetal"
        case .dxmt:
            return "DXMT"
        case .dxvk:
            return "DXVK"
        case .wined3d:
            return "WineD3D"
        }
    }
}

extension RuntimeSource {
    var displayName: String {
        switch self {
        case .environmentOverride:
            return "OW_RUNTIME Override"
        case .appBundle:
            return "App Bundle"
        case .explicitPath:
            return "Explicit Path"
        }
    }
}

/// High-level milestone within `SteamManager.install` (VC++ prerequisites followed by Steam setup).
enum SteamInstallStage: Int, CaseIterable, Equatable, Sendable {
    case preparing = 0
    case vcRedistX86 = 1
    case vcRedistX64 = 2
    case steamSetup = 3

    static let visibleSteps: [SteamInstallStage] = [.vcRedistX86, .vcRedistX64, .steamSetup]

    var displayTitle: String {
        switch self {
        case .preparing:
            return "Preparing Bottle"
        case .vcRedistX86:
            return "Microsoft VC++ 2015–2022 (x86)"
        case .vcRedistX64:
            return "Microsoft VC++ 2015–2022 (x64)"
        case .steamSetup:
            return "Windows Steam (SteamSetup.exe)"
        }
    }

    var shortStepTitle: String {
        switch self {
        case .preparing:
            return "Prepare"
        case .vcRedistX86:
            return "VC++ x86"
        case .vcRedistX64:
            return "VC++ x64"
        case .steamSetup:
            return "Steam Setup"
        }
    }
}

extension SteamInstallProgress {
    var stage: SteamInstallStage {
        let lower = message.lowercased()
        if lower.contains("preparing") {
            return .preparing
        }
        if lower.contains("vc++") && lower.contains("x64") {
            return .vcRedistX64
        }
        if lower.contains("vc++") && lower.contains("x86") {
            return .vcRedistX86
        }
        return .steamSetup
    }
}

extension SteamInstallProgress.Phase {
    var displayTitle: String {
        switch self {
        case .downloading:
            return "Downloading"
        case .verifying:
            return "Verifying"
        case .installing:
            return "Installing"
        case .finished:
            return "Finished"
        }
    }
}

/// Central observable state coordinator for the Open Window SwiftUI app.
@Observable
@MainActor
final class AppModel {
    static let supportedWindowsVersions: [(id: String, label: String)] = [
        ("win10", "Windows 10"),
        ("win11", "Windows 11"),
        ("win81", "Windows 8.1"),
        ("win7", "Windows 7")
    ]

    // MARK: - Services

    let paths: OpenWindowPaths
    private let bundleURL: URL
    private let bottleManager: BottleManager
    private let processManager: WineProcessManager
    private let steamManager: SteamManager
    private let headerCache: SteamHeaderCache
    private let d3dmetalManager: D3DMetalManager
    private let cleanupManager: CleanupManager
    private let rosettaChecker: SystemRosettaChecker

    // MARK: - Navigation & Selection

    var selectedTab: SidebarTab = .library
    var selectedBottleName: String?
    var gameSearchText: String = ""

    // MARK: - System & Runtime State

    public private(set) var translocationStatus: AppTranslocationStatus
    private(set) var rosettaStatus: RosettaStatus?
    private(set) var isCheckingRosetta = false
    private(set) var runtime: WineRuntime?
    private(set) var runtimeErrorMessage: String?
    private(set) var d3dmetalComponents: [D3DMetalComponent] = []
    private(set) var compatDB: CompatDB = CompatDB()
    private(set) var footprintReport: FootprintReport?
    private(set) var isLoadingFootprint = false

    // MARK: - Bottles, Steam & Games State

    private(set) var bottles: [BottleConfig] = []
    private(set) var isSteamInstalled = false
    private(set) var games: [SteamGame] = []
    private(set) var isLoadingGames = false
    private(set) var runningPIDsByBottle: [String: [Int32]] = [:]
    private(set) var isLaunchingSteam = false
    private(set) var steamLaunchMessage: String?
    private(set) var launchingSteamBottleName: String?
    private(set) var launchingGameIDs: Set<Int> = []
    private(set) var isStoppingProcesses = false

    // MARK: - Cancellable Long Operations & Errors

    private(set) var activeOperation: ActiveOperation?
    private(set) var isCancellingOperation = false
    var errorMessage: String?
    var statusBannerMessage: String?

    @ObservationIgnored private var activeOperationTask: Task<Void, Never>?
    @ObservationIgnored private var activeOperationID: UUID?
    @ObservationIgnored private var steamLaunchGraceTask: Task<Void, Never>?
    @ObservationIgnored private var steamLaunchID: UUID?
    @ObservationIgnored private var processPollingTask: Task<Void, Never>?
    @ObservationIgnored private var isAppActive = false
    @ObservationIgnored private let bottleMutationQueue = BottleMutationQueue()

    init(paths: OpenWindowPaths = .live, bundleURL: URL = Bundle.main.bundleURL) {
        self.paths = paths
        self.bundleURL = bundleURL
        self.translocationStatus = AppTranslocation.check(bundleURL: bundleURL)
        let processMgr = WineProcessManager(paths: paths, bundleURL: bundleURL)
        self.processManager = processMgr
        self.bottleManager = BottleManager(paths: paths, processManager: processMgr, bundleURL: bundleURL)
        self.steamManager = SteamManager(paths: paths, bottleManager: bottleManager, processManager: processMgr)
        self.headerCache = SteamHeaderCache(paths: paths)
        self.d3dmetalManager = D3DMetalManager(paths: paths)
        self.cleanupManager = CleanupManager(paths: paths, processManager: processMgr)
        self.rosettaChecker = SystemRosettaChecker()
    }

    // MARK: - Computed Properties

    var isAppTranslocated: Bool {
        translocationStatus.isTranslocated
    }

    var activeBottle: BottleConfig? {
        guard let selectedBottleName else { return nil }
        return bottles.first { $0.name == selectedBottleName }
    }

    var latestD3DMetal: D3DMetalComponent? {
        d3dmetalComponents.first
    }

    var isRosettaSatisfied: Bool {
        guard let rosettaStatus else { return false }
        if rosettaStatus.isAppleSilicon {
            return rosettaStatus.isRosettaAvailable
        }
        return true
    }

    var isRosettaMissing: Bool {
        guard let rosettaStatus else { return false }
        return rosettaStatus.isAppleSilicon && !rosettaStatus.isRosettaAvailable
    }

    var needsOnboarding: Bool {
        isRosettaMissing || runtime == nil || bottles.isEmpty || !isSteamInstalled
    }

    var canRunWindowsProcesses: Bool {
        !isAppTranslocated && isRosettaSatisfied && runtime != nil
    }

    var hasActiveOperation: Bool {
        activeOperation != nil
    }

    var activeSteamInstall: (bottle: String, progress: SteamInstallProgress)? {
        guard case let .installingSteam(bottle, progress) = activeOperation else {
            return nil
        }
        return (bottle, progress)
    }

    var activeBottleRunningPIDs: [Int32] {
        guard let selectedBottleName else { return [] }
        return runningPIDsByBottle[selectedBottleName] ?? []
    }

    var totalRunningPIDCount: Int {
        runningPIDsByBottle.values.reduce(0) { $0 + $1.count }
    }

    var runningBottleNames: [String] {
        runningPIDsByBottle
            .filter { !$0.value.isEmpty }
            .map(\.key)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var isAnyBottleRunning: Bool {
        totalRunningPIDCount > 0
    }

    var sidebarRunningPIDCount: Int {
        let activeCount = activeBottleRunningPIDs.count
        return activeCount > 0 ? activeCount : totalRunningPIDCount
    }

    var filteredGames: [SteamGame] {
        let query = gameSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return games }
        return games.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || String($0.appID).contains(query)
        }
    }

    var availableGraphicsBackends: [GraphicsBackend] {
        if let runtime {
            return runtime.availableGraphicsBackends(d3dmetal: latestD3DMetal)
        }
        var backends: [GraphicsBackend] = []
        if latestD3DMetal != nil {
            backends.append(.d3dmetal)
        }
        backends.append(.wined3d)
        return backends
    }

    func isBackendAvailable(_ backend: GraphicsBackend) -> Bool {
        switch backend {
        case .auto, .wined3d:
            return true
        case .d3dmetal:
            return latestD3DMetal != nil
        case .dxmt, .dxvk:
            guard let runtime else { return false }
            return runtime.availableGraphicsBackends(d3dmetal: latestD3DMetal).contains(backend)
        }
    }

    func backendUnavailableReason(_ backend: GraphicsBackend) -> String? {
        switch backend {
        case .auto, .wined3d:
            return nil
        case .d3dmetal:
            return latestD3DMetal == nil ? "Requires Import" : nil
        case .dxmt, .dxvk:
            guard let runtime else { return "Runtime Missing" }
            return runtime.availableGraphicsBackends(d3dmetal: latestD3DMetal).contains(backend)
                ? nil
                : "Unavailable"
        }
    }

    func backendPickerLabel(for backend: GraphicsBackend) -> String {
        if let reason = backendUnavailableReason(backend) {
            return "\(backend.displayName) (\(reason))"
        }
        return backend.displayName
    }

    // MARK: - Lifecycle & Polling

    func bootstrap() async {
        await refreshAll()
    }

    func refreshAll() async {
        refreshTranslocationStatus()
        await refreshRosetta()
        refreshRuntime()
        refreshD3DMetal()
        refreshCompatDB()
        await refreshBottles()
        await refreshRunningStatus()
        await refreshFootprint()
    }

    func refreshTranslocationStatus() {
        translocationStatus = AppTranslocation.check(bundleURL: bundleURL)
    }

    private func ensureNotTranslocated() -> Bool {
        do {
            try AppTranslocation.assertNotTranslocated(bundleURL: bundleURL)
            refreshTranslocationStatus()
            return true
        } catch {
            refreshTranslocationStatus()
            errorMessage = error.localizedDescription
            return false
        }
    }

    func setAppActive(_ active: Bool) {
        guard isAppActive != active else { return }
        isAppActive = active
        if active {
            startProcessPolling()
        } else {
            stopProcessPolling()
        }
    }

    private func startProcessPolling() {
        processPollingTask?.cancel()
        processPollingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isAppActive {
                await self.refreshRunningStatus()
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    break
                }
            }
        }
    }

    private func stopProcessPolling() {
        processPollingTask?.cancel()
        processPollingTask = nil
    }

    // MARK: - Refresh Queries

    func refreshRosetta() async {
        isCheckingRosetta = true
        let status = await rosettaChecker.check()
        rosettaStatus = status
        isCheckingRosetta = false
    }

    func refreshRuntime() {
        do {
            runtime = try WineRuntime.locate()
            runtimeErrorMessage = nil
        } catch {
            runtime = nil
            runtimeErrorMessage = error.localizedDescription
        }
    }

    func refreshD3DMetal() {
        do {
            d3dmetalComponents = try d3dmetalManager.discoverAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshCompatDB() {
        do {
            compatDB = try CompatDB.load(paths: paths)
        } catch {
            // Fall back to bundled if user override file is unreadable, while surfacing the error.
            errorMessage = error.localizedDescription
            if let bundled = try? CompatDB.loadBundled() {
                compatDB = bundled
            }
        }
    }

    func refreshFootprint() async {
        isLoadingFootprint = true
        let manager = cleanupManager
        do {
            let report = try await Task.detached(priority: .utility) {
                try manager.footprint()
            }.value
            footprintReport = report
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingFootprint = false
    }

    func refreshBottles() async {
        let manager = bottleManager
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try manager.list()
            }.value
            bottles = loaded
            reconcileSelectedBottle()
            await refreshActiveBottleSteamAndGames()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectBottle(named name: String?) async {
        selectedBottleName = name
        await refreshActiveBottleSteamAndGames()
    }

    func refreshGames() async {
        await refreshActiveBottleSteamAndGames()
    }

    private func reconcileSelectedBottle() {
        if let current = selectedBottleName,
           bottles.contains(where: { $0.name == current }) {
            return
        }
        if let steamBottle = bottles.first(where: { $0.name == "steam" })
            ?? bottles.first(where: { $0.name.caseInsensitiveCompare("steam") == .orderedSame }) {
            selectedBottleName = steamBottle.name
        } else {
            selectedBottleName = bottles.first?.name
        }
    }

    private func refreshActiveBottleSteamAndGames() async {
        guard let bottleName = selectedBottleName else {
            isSteamInstalled = false
            games = []
            return
        }

        isLoadingGames = true
        let steamMgr = steamManager
        do {
            let (installed, discoveredGames) = try await Task.detached(priority: .userInitiated) {
                let installed = try steamMgr.isSteamInstalled(inBottle: bottleName)
                let discovered = installed ? try steamMgr.installedGames(inBottle: bottleName) : []
                return (installed, discovered)
            }.value
            if selectedBottleName == bottleName {
                isSteamInstalled = installed
                games = discoveredGames
            }
        } catch {
            if selectedBottleName == bottleName {
                isSteamInstalled = false
                games = []
                errorMessage = error.localizedDescription
            }
        }
        isLoadingGames = false
    }

    func refreshRunningStatus() async {
        var names = Set(bottles.map(\.name))
        if let selectedBottleName {
            names.insert(selectedBottleName)
        }
        for existing in runningPIDsByBottle.keys {
            names.insert(existing)
        }

        var updated: [String: [Int32]] = [:]
        for name in names {
            let pids = await processManager.runningPIDs(bottle: name)
            if !pids.isEmpty {
                updated[name] = pids
            }
        }
        runningPIDsByBottle = updated
    }

    // MARK: - Cancellable Long Operations

    func createBottle(
        name: String,
        windowsVersion: String = "win10",
        graphicsBackend: GraphicsBackend = .auto
    ) {
        guard ensureNotTranslocated() else { return }
        guard activeOperation == nil else { return }
        guard let runtime else {
            errorMessage = runtimeErrorMessage ?? "Wine runtime is not available."
            return
        }
        guard isRosettaSatisfied else {
            errorMessage = OpenWindowError.rosettaNotInstalled.localizedDescription
            return
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try OpenWindowPaths.validateComponentName(trimmedName)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let opID = UUID()
        activeOperationID = opID
        isCancellingOperation = false
        statusBannerMessage = nil
        activeOperation = .creatingBottle(name: trimmedName, message: "Preparing bottle '\(trimmedName)'...")

        let manager = bottleManager
        let d3dmetal = latestD3DMetal

        activeOperationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let initial = BottleConfig(
                    name: trimmedName,
                    windowsVersion: windowsVersion,
                    graphicsBackend: graphicsBackend
                )
                let created = try await manager.create(
                    name: trimmedName,
                    runtime: runtime,
                    initialConfig: initial,
                    d3dmetal: d3dmetal
                ) { [weak model = self] message in
                    Task { @MainActor in
                        guard let model, model.activeOperationID == opID else { return }
                        model.activeOperation = .creatingBottle(name: trimmedName, message: message)
                    }
                }
                self.finishOperation(id: opID)
                self.selectedBottleName = created.name
                self.statusBannerMessage = "Bottle '\(created.name)' created."
                await self.refreshBottles()
                await self.refreshFootprint()
            } catch let error as OpenWindowError where error == .cancelled {
                self.finishOperation(id: opID)
                self.statusBannerMessage = "Bottle creation cancelled."
                await self.refreshBottles()
                await self.refreshFootprint()
            } catch is CancellationError {
                self.finishOperation(id: opID)
                self.statusBannerMessage = "Bottle creation cancelled."
                await self.refreshBottles()
                await self.refreshFootprint()
            } catch {
                self.finishOperation(id: opID)
                self.errorMessage = error.localizedDescription
                await self.refreshBottles()
            }
        }
    }

    func installSteam(inBottle bottleName: String) {
        guard ensureNotTranslocated() else { return }
        guard activeOperation == nil else { return }
        guard let runtime else {
            errorMessage = runtimeErrorMessage ?? "Wine runtime is not available."
            return
        }
        guard isRosettaSatisfied else {
            errorMessage = OpenWindowError.rosettaNotInstalled.localizedDescription
            return
        }

        let opID = UUID()
        activeOperationID = opID
        isCancellingOperation = false
        statusBannerMessage = nil
        activeOperation = .installingSteam(
            bottle: bottleName,
            progress: SteamInstallProgress(
                phase: .installing,
                fractionCompleted: nil,
                message: "Preparing bottle '\(bottleName)' (enabling MSync and resetting wineserver)..."
            )
        )

        let steamMgr = steamManager
        let d3dmetal = latestD3DMetal

        activeOperationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await steamMgr.install(
                    inBottle: bottleName,
                    runtime: runtime,
                    d3dmetal: d3dmetal
                ) { [weak model = self] progress in
                    Task { @MainActor in
                        guard let model, model.activeOperationID == opID else { return }
                        model.activeOperation = .installingSteam(bottle: bottleName, progress: progress)
                    }
                }
                self.finishOperation(id: opID)
                self.statusBannerMessage = "Steam installed in bottle '\(bottleName)'. Click Open Steam to launch — first launch self-updates to 64-bit and may take a minute."
                await self.refreshActiveBottleSteamAndGames()
                await self.refreshRunningStatus()
                await self.refreshFootprint()
            } catch let error as OpenWindowError where error == .cancelled {
                self.finishOperation(id: opID)
                self.statusBannerMessage = "Steam installation cancelled."
                await self.refreshActiveBottleSteamAndGames()
                await self.refreshRunningStatus()
            } catch is CancellationError {
                self.finishOperation(id: opID)
                self.statusBannerMessage = "Steam installation cancelled."
                await self.refreshActiveBottleSteamAndGames()
                await self.refreshRunningStatus()
            } catch {
                self.finishOperation(id: opID)
                self.errorMessage = error.localizedDescription
                await self.refreshActiveBottleSteamAndGames()
                await self.refreshRunningStatus()
            }
        }
    }

    func cancelActiveOperation() {
        guard let activeOperation, activeOperation.isCancellable, !isCancellingOperation else {
            return
        }
        isCancellingOperation = true
        activeOperationTask?.cancel()
    }

    private func finishOperation(id: UUID) {
        guard activeOperationID == id else { return }
        activeOperationTask = nil
        activeOperationID = nil
        activeOperation = nil
        isCancellingOperation = false
    }

    // MARK: - Launching & Process Control

    func dismissSteamLaunchStatus() {
        clearSteamLaunchState()
    }

    func openSteam() async {
        guard ensureNotTranslocated() else { return }
        guard !isLaunchingSteam else { return }
        guard let bottleName = selectedBottleName else {
            errorMessage = "Select or create a bottle first."
            return
        }
        guard let runtime else {
            errorMessage = runtimeErrorMessage ?? "Wine runtime is not available."
            return
        }
        guard isRosettaSatisfied else {
            errorMessage = OpenWindowError.rosettaNotInstalled.localizedDescription
            return
        }

        let launchID = UUID()
        steamLaunchGraceTask?.cancel()
        steamLaunchGraceTask = nil
        steamLaunchID = launchID
        isLaunchingSteam = true
        launchingSteamBottleName = bottleName
        steamLaunchMessage = "Starting Steam in '\(bottleName)' — first launch self-updates from 32-bit (i386) to 64-bit (x86_64) and may take a minute."

        do {
            let tracked = try await steamManager.launchSteam(
                inBottle: bottleName,
                runtime: runtime,
                d3dmetal: latestD3DMetal
            )
            guard steamLaunchID == launchID else { return }
            steamLaunchMessage = "Steam is starting in '\(bottleName)' — first launch self-updates from 32-bit (i386) to 64-bit (x86_64) and may take a minute before the Steam window appears."
            await refreshRunningStatus()
            startSteamLaunchGraceMonitor(
                bottleName: bottleName,
                launchedPID: tracked.pid,
                launchID: launchID
            )
        } catch {
            clearSteamLaunchState(matching: launchID)
            errorMessage = error.localizedDescription
        }
    }

    private func startSteamLaunchGraceMonitor(
        bottleName: String,
        launchedPID: Int32,
        launchID: UUID
    ) {
        steamLaunchGraceTask?.cancel()
        steamLaunchGraceTask = Task { @MainActor [weak self] in
            let minimumVisibleDuration = Duration.seconds(8)
            let maximumGraceDuration = Duration.seconds(15)
            let pollInterval = Duration.seconds(1)
            let clock = ContinuousClock()
            let startedAt = clock.now

            while !Task.isCancelled {
                guard let self, self.steamLaunchID == launchID else { return }

                let elapsed = clock.now - startedAt
                if elapsed >= maximumGraceDuration {
                    self.clearSteamLaunchState(matching: launchID)
                    return
                }

                if elapsed >= minimumVisibleDuration {
                    await self.refreshRunningStatus()
                    guard !Task.isCancelled, self.steamLaunchID == launchID else { return }
                    let runningPIDs = self.runningPIDsByBottle[bottleName] ?? []
                    if runningPIDs.contains(launchedPID) || !runningPIDs.isEmpty {
                        self.clearSteamLaunchState(matching: launchID)
                        return
                    }
                }

                do {
                    try await Task.sleep(for: pollInterval)
                } catch {
                    return
                }
            }
        }
    }

    private func clearSteamLaunchState(matching id: UUID? = nil) {
        if let id, steamLaunchID != id {
            return
        }
        steamLaunchGraceTask?.cancel()
        steamLaunchGraceTask = nil
        steamLaunchID = nil
        isLaunchingSteam = false
        steamLaunchMessage = nil
        launchingSteamBottleName = nil
    }

    func launchGame(_ game: SteamGame) async {
        guard ensureNotTranslocated() else { return }
        guard let bottleName = selectedBottleName else {
            errorMessage = "Select a bottle first."
            return
        }
        guard let runtime else {
            errorMessage = runtimeErrorMessage ?? "Wine runtime is not available."
            return
        }
        guard isRosettaSatisfied else {
            errorMessage = OpenWindowError.rosettaNotInstalled.localizedDescription
            return
        }

        launchingGameIDs.insert(game.appID)
        defer { launchingGameIDs.remove(game.appID) }

        do {
            _ = try await steamManager.launchGame(
                appID: game.appID,
                inBottle: bottleName,
                runtime: runtime,
                d3dmetal: latestD3DMetal
            )
            await refreshRunningStatus()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func forceQuit(bottleName: String) async {
        isStoppingProcesses = true
        defer { isStoppingProcesses = false }

        if launchingSteamBottleName == bottleName {
            clearSteamLaunchState()
        }

        do {
            try await processManager.kill(bottle: bottleName, runtime: runtime)
            await refreshRunningStatus()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func forceQuitRunningTarget() async {
        let targets: [String]
        if let activeName = selectedBottleName, !(runningPIDsByBottle[activeName] ?? []).isEmpty {
            targets = [activeName]
        } else {
            targets = runningBottleNames
        }

        guard !targets.isEmpty else { return }
        isStoppingProcesses = true
        defer { isStoppingProcesses = false }

        if let launchingBottle = launchingSteamBottleName, targets.contains(launchingBottle) {
            clearSteamLaunchState()
        }

        for name in targets {
            do {
                try await processManager.kill(bottle: name, runtime: runtime)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        await refreshRunningStatus()
    }

    // MARK: - Bottle Management

    func renameBottle(from oldName: String, to newName: String) async throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = try await bottleManager.rename(from: oldName, to: trimmed)
        if selectedBottleName == oldName {
            selectedBottleName = updated.name
        }
        await refreshBottles()
        await refreshRunningStatus()
    }

    func deleteBottle(named name: String) async {
        guard activeOperation == nil else { return }
        let opID = UUID()
        activeOperationID = opID
        activeOperation = .deletingBottle(name: name)

        let manager = bottleManager
        let currentRuntime = runtime
        if launchingSteamBottleName == name {
            clearSteamLaunchState()
        }
        do {
            try await manager.delete(named: name, runtime: currentRuntime)
            if selectedBottleName == name {
                selectedBottleName = nil
            }
            finishOperation(id: opID)
            await refreshBottles()
            await refreshRunningStatus()
            await refreshFootprint()
        } catch {
            finishOperation(id: opID)
            errorMessage = error.localizedDescription
        }
    }

    func updateBottle(
        named bottleName: String,
        _ transform: @Sendable @escaping (inout BottleConfig) -> Void
    ) async {
        let manager = bottleManager
        do {
            let previous = bottles.first { $0.name == bottleName }
            let updated = try await bottleMutationQueue.run {
                try manager.update(named: bottleName, transform)
            }
            replaceBottleInMemory(updated)
            if previous?.retina != updated.retina, let runtime {
                try await manager.applyRetinaMode(bottle: bottleName, runtime: runtime, d3dmetal: latestD3DMetal)
            }
        } catch {
            errorMessage = error.localizedDescription
            await refreshBottles()
        }
    }

    func updateSharedFolder(bottleNamed bottleName: String, folderURL: URL?) async {
        let manager = bottleManager
        let value = folderURL?.path ?? "none"
        do {
            let updated = try await bottleMutationQueue.run {
                try manager.setSetting(bottle: bottleName, key: "sharedFolder", value: value)
            }
            replaceBottleInMemory(updated)
        } catch {
            errorMessage = error.localizedDescription
            await refreshBottles()
        }
    }

    /// Stores the override under the app ID key (dropping a legacy `steam:<appid>` key) and rewrites
    /// the bottle's runtime compat file. The runtime hook matches the app ID through the SteamAppId
    /// variable Steam gives the game, so the change reaches the game's next start even when Steam
    /// is already running.
    func savePerGameOverride(
        bottleNamed bottleName: String,
        appID: Int,
        override newValue: PerGameOverride?
    ) async throws {
        let manager = bottleManager
        let paths = paths
        let updated = try await bottleMutationQueue.run {
            try PerGameSettings.store(newValue, for: String(appID), bottle: bottleName, manager: manager, paths: paths)
        }
        replaceBottleInMemory(updated)
    }

    func readBottleLogs(named bottleName: String, maxLines: Int = 500) async throws -> String {
        try await processManager.readLogs(bottle: bottleName, maxLines: maxLines)
    }

    private func replaceBottleInMemory(_ updated: BottleConfig) {
        if let index = bottles.firstIndex(where: { $0.name == updated.name }) {
            bottles[index] = updated
        } else {
            bottles.append(updated)
            bottles.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    // MARK: - CompatDB, Headers, D3DMetal & Cleanup

    func compatEntry(forGameAppID appID: Int) -> CompatEntry? {
        compatDB.resolve(exeName: nil, steamAppID: appID)
    }

    func fetchHeaderImageURL(for appID: Int) async -> URL? {
        do {
            return try await headerCache.fetchHeaderImage(for: appID)
        } catch {
            return nil
        }
    }

    func importD3DMetal(from sourceURL: URL, version: String?) async {
        let manager = d3dmetalManager
        let trimmedVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines)
        let versionArg = (trimmedVersion?.isEmpty == false) ? trimmedVersion : nil

        do {
            let imported = try await Task.detached(priority: .userInitiated) {
                try manager.importComponent(from: sourceURL, version: versionArg)
            }.value
            refreshD3DMetal()
            await refreshFootprint()
            statusBannerMessage = "Imported D3DMetal \(imported.version)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearCachesAndLogs() async {
        do {
            let report = try await cleanupManager.uninstall(all: false, runtime: nil)
            footprintReport = report
            statusBannerMessage = "Cleared caches and logs."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func uninstallAllData() async {
        guard activeOperation == nil else { return }
        let opID = UUID()
        activeOperationID = opID
        activeOperation = .uninstalling

        let currentRuntime = runtime
        clearSteamLaunchState()
        do {
            let report = try await cleanupManager.uninstall(all: true, runtime: currentRuntime)
            footprintReport = report
            selectedBottleName = nil
            bottles = []
            games = []
            isSteamInstalled = false
            d3dmetalComponents = []
            runningPIDsByBottle = [:]
            finishOperation(id: opID)
            refreshCompatDB()
            statusBannerMessage = "Removed all Open Window data."
        } catch {
            finishOperation(id: opID)
            errorMessage = error.localizedDescription
            await refreshBottles()
            await refreshFootprint()
        }
    }
}

private actor BottleMutationQueue {
    func run<T: Sendable>(_ operation: @Sendable () throws -> T) throws -> T {
        try operation()
    }
}
