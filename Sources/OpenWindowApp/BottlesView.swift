import AppKit
import OpenWindowKit
import SwiftUI

struct BottlesView: View {
    @Bindable var model: AppModel

    @State private var inspectedBottleName: String?
    @State private var isShowingCreateSheet = false
    @State private var bottleToRename: BottleConfig?
    @State private var bottleForLogs: BottleConfig?
    @State private var bottlePendingDelete: BottleConfig?

    private var inspectedBottle: BottleConfig? {
        if let inspectedBottleName,
           let match = model.bottles.first(where: { $0.name == inspectedBottleName }) {
            return match
        }
        return model.activeBottle ?? model.bottles.first
    }

    var body: some View {
        HStack(spacing: 0) {
            bottleListPane
                .frame(minWidth: 210, idealWidth: 240, maxWidth: 270)

            Divider()

            bottleDetailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Bottles")
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    Task {
                        await model.refreshBottles()
                        await model.refreshRunningStatus()
                    }
                } label: {
                    Label("Refresh Bottles", systemImage: "arrow.clockwise")
                }

                Button {
                    isShowingCreateSheet = true
                } label: {
                    Label("New Bottle", systemImage: "plus")
                }
                .disabled(!model.canRunWindowsProcesses || model.hasActiveOperation)
                .help("Create a new Wine bottle")
            }
        }
        .onAppear {
            reconcileInspectedBottle()
        }
        .onChange(of: model.bottles) { _, _ in
            reconcileInspectedBottle()
        }
        .onChange(of: model.selectedBottleName) { _, newValue in
            if inspectedBottleName == nil, let newValue {
                inspectedBottleName = newValue
            }
        }
        .sheet(isPresented: $isShowingCreateSheet) {
            CreateBottleSheet(model: model) { createdName in
                inspectedBottleName = createdName
            }
        }
        .sheet(item: $bottleToRename) { bottle in
            RenameBottleSheet(model: model, bottle: bottle) { newName in
                if inspectedBottleName == bottle.name {
                    inspectedBottleName = newName
                }
            }
        }
        .sheet(item: $bottleForLogs) { bottle in
            BottleLogsSheet(model: model, bottle: bottle)
        }
        .confirmationDialog(
            "Delete Bottle '\(bottlePendingDelete?.name ?? "")'?",
            isPresented: Binding(
                get: { bottlePendingDelete != nil },
                set: { isPresented in
                    if !isPresented {
                        bottlePendingDelete = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Bottle", role: .destructive) {
                if let target = bottlePendingDelete {
                    bottlePendingDelete = nil
                    Task {
                        await model.deleteBottle(named: target.name)
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                bottlePendingDelete = nil
            }
        } message: {
            Text("This stops any running Wine processes in the bottle and permanently deletes its drive_c prefix, settings, and logs.")
        }
    }

    // MARK: - Left Bottle List

    @ViewBuilder
    private var bottleListPane: some View {
        VStack(spacing: 0) {
            if model.bottles.isEmpty {
                ContentUnavailableView(
                    "No Bottles",
                    systemImage: "shippingbox",
                    description: Text("Create a bottle to run Windows software.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(
                    model.bottles,
                    selection: Binding<String?>(
                        get: { inspectedBottle?.name },
                        set: { inspectedBottleName = $0 }
                    )
                ) { bottle in
                    let pids = model.runningPIDsByBottle[bottle.name] ?? []
                    HStack(spacing: 8) {
                        Image(systemName: "shippingbox.fill")
                            .foregroundStyle(bottle.name == model.selectedBottleName ? Color.accentColor : .secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(bottle.name)
                                .font(.body.weight(bottle.name == model.selectedBottleName ? .semibold : .regular))
                                .lineLimit(1)

                            Text("\(bottle.windowsVersion) • \(bottle.graphicsBackend.displayName)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if !pids.isEmpty {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                                Text("\(pids.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .help("\(pids.count) running process(es)")
                        }
                    }
                    .tag(bottle.name)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Right Bottle Detail

    @ViewBuilder
    private var bottleDetailPane: some View {
        VStack(spacing: 0) {
            if case let .creatingBottle(name, message) = model.activeOperation {
                ActiveBottleCreationBanner(
                    bottleName: name,
                    message: message,
                    isCancelling: model.isCancellingOperation,
                    onCancel: { model.cancelActiveOperation() }
                )
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }

            if let bottle = inspectedBottle {
                BottleDetailInspector(
                    model: model,
                    bottle: bottle,
                    onRename: { bottleToRename = bottle },
                    onViewLogs: { bottleForLogs = bottle },
                    onRequestDelete: { bottlePendingDelete = bottle }
                )
            } else {
                ContentUnavailableView {
                    Label("Select or Create a Bottle", systemImage: "shippingbox")
                } description: {
                    if model.isAppTranslocated {
                        Text(model.translocationStatus.userGuidance ?? AppTranslocation.guidanceMessage)
                    } else if model.canRunWindowsProcesses {
                        Text("Create a Wine bottle to isolate Windows Steam and games.")
                    } else {
                        Text("Ensure Rosetta 2 and the Wine runtime are available before creating a bottle.")
                    }
                } actions: {
                    Button("New Bottle") {
                        isShowingCreateSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canRunWindowsProcesses || model.hasActiveOperation)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func reconcileInspectedBottle() {
        if let current = inspectedBottleName,
           model.bottles.contains(where: { $0.name == current }) {
            return
        }
        inspectedBottleName = model.selectedBottleName ?? model.bottles.first?.name
    }
}

private struct ActiveBottleCreationBanner: View {
    let bottleName: String
    let message: String
    let isCancelling: Bool
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 2) {
                Text("Creating Bottle '\(bottleName)'")
                    .font(.subheadline.weight(.semibold))
                Text(isCancelling ? "Cancelling and cleaning up..." : message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Cancel", role: .cancel, action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isCancelling)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }
}

private struct BottleDetailInspector: View {
    @Bindable var model: AppModel
    let bottle: BottleConfig
    let onRename: () -> Void
    let onViewLogs: () -> Void
    let onRequestDelete: () -> Void

    private var runningPIDs: [Int32] {
        model.runningPIDsByBottle[bottle.name] ?? []
    }

    private var isRunning: Bool {
        !runningPIDs.isEmpty
    }

    private var isActiveBottle: Bool {
        model.selectedBottleName == bottle.name
    }

    private var bottleURL: URL? {
        try? model.paths.bottleDirectory(named: bottle.name)
    }

    var body: some View {
        Form {
            headerSection
            defaultsSection
            sharedFolderSection
            detailsSection
        }
        .formStyle(.grouped)
    }

    private var headerSection: some View {
        Section {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(bottle.name)
                            .font(.title2.weight(.semibold))

                        if isActiveBottle {
                            Text("Active")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }

                        if isRunning {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                                Text("Running (\(runningPIDs.count) PID\(runningPIDs.count == 1 ? "" : "s"))")
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }

                    Text("Created \(bottle.createdAt.formatted(date: .abbreviated, time: .shortened)) • Updated \(bottle.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            HStack(spacing: 8) {
                if !isActiveBottle {
                    Button("Set Active") {
                        Task {
                            await model.selectBottle(named: bottle.name)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button("Rename...", action: onRename)
                    .disabled(isRunning || model.hasActiveOperation)
                    .help(isRunning ? "Stop the bottle before renaming it." : "Rename bottle")

                Button("View Logs...", action: onViewLogs)

                if isRunning {
                    Button("Force Quit", role: .destructive) {
                        Task {
                            await model.forceQuit(bottleName: bottle.name)
                        }
                    }
                    .disabled(model.isStoppingProcesses)
                }

                Spacer()

                Button("Delete...", role: .destructive, action: onRequestDelete)
                    .disabled(model.hasActiveOperation)
            }
        }
    }

    private var defaultsSection: some View {
        Section("Bottle Defaults") {
            Picker(
                "Windows Version",
                selection: Binding<String>(
                    get: { bottle.windowsVersion },
                    set: { newVersion in
                        Task {
                            await model.updateBottle(named: bottle.name) { $0.windowsVersion = newVersion }
                        }
                    }
                )
            ) {
                ForEach(AppModel.supportedWindowsVersions, id: \.id) { entry in
                    Text("\(entry.label) (\(entry.id))").tag(entry.id)
                }
                if !AppModel.supportedWindowsVersions.contains(where: { $0.id == bottle.windowsVersion }) {
                    Text(bottle.windowsVersion).tag(bottle.windowsVersion)
                }
            }

            Picker(
                "Graphics Backend",
                selection: Binding<GraphicsBackend>(
                    get: { bottle.graphicsBackend },
                    set: { newBackend in
                        Task {
                            await model.updateBottle(named: bottle.name) { $0.graphicsBackend = newBackend }
                        }
                    }
                )
            ) {
                ForEach(GraphicsBackend.allCases, id: \.self) { backend in
                    Text(model.backendPickerLabel(for: backend)).tag(backend)
                }
            }

            if let unavailableReason = model.backendUnavailableReason(bottle.graphicsBackend) {
                Text("\(bottle.graphicsBackend.displayName) is currently unavailable (\(unavailableReason)). Processes will fall back automatically.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Toggle(
                "MSync (Mach Synchronization)",
                isOn: Binding(
                    get: { bottle.msync },
                    set: { newValue in
                        Task {
                            await model.updateBottle(named: bottle.name) { $0.msync = newValue }
                        }
                    }
                )
            )

            Toggle(
                "Rosetta AVX (ROSETTA_ADVERTISE_AVX)",
                isOn: Binding(
                    get: { bottle.avx },
                    set: { newValue in
                        Task {
                            await model.updateBottle(named: bottle.name) { $0.avx = newValue }
                        }
                    }
                )
            )

            Toggle(
                "Metal Performance HUD",
                isOn: Binding(
                    get: { bottle.metalHUD },
                    set: { newValue in
                        Task {
                            await model.updateBottle(named: bottle.name) { $0.metalHUD = newValue }
                        }
                    }
                )
            )

            Toggle(
                "Retina Mode",
                isOn: Binding(
                    get: { bottle.retina },
                    set: { newValue in
                        Task {
                            await model.updateBottle(named: bottle.name) { $0.retina = newValue }
                        }
                    }
                )
            )
        }
    }

    private var sharedFolderSection: some View {
        Section("Opt-In Shared Folder (S:)") {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    if let sharedFolder = bottle.sharedFolder {
                        Text(sharedFolder.path)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)
                    } else {
                        Text("None (fully isolated)")
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button("Choose Folder...") {
                    chooseSharedFolder()
                }

                if bottle.sharedFolder != nil {
                    Button("Clear", role: .destructive) {
                        Task {
                            await model.updateSharedFolder(bottleNamed: bottle.name, folderURL: nil)
                        }
                    }
                }
            }

            Label(
                "Safety rule: Drive Z: (macOS root /) is always unmapped, and shell folders inside drive_c are real directories. Only the folder chosen here is mapped to S:.",
                systemImage: "lock.shield"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var detailsSection: some View {
        Section("Bottle Metadata") {
            LabeledContent("Per-Game Overrides", value: "\(bottle.perGame.count)")

            if let bottleURL {
                LabeledContent("Location") {
                    HStack(spacing: 8) {
                        Text(bottleURL.path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(2)

                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([bottleURL])
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    @MainActor
    private func chooseSharedFolder() {
        let panel = NSOpenPanel()
        panel.title = "Select Shared Folder for '\(bottle.name)'"
        panel.message = "Only this directory will be exposed to Windows applications as drive S:."
        panel.prompt = "Share Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let existing = bottle.sharedFolder {
            panel.directoryURL = existing
        }

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return
        }

        Task {
            await model.updateSharedFolder(bottleNamed: bottle.name, folderURL: selectedURL)
        }
    }
}

private struct CreateBottleSheet: View {
    @Bindable var model: AppModel
    let onCreated: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var windowsVersion = "win10"
    @State private var graphicsBackend: GraphicsBackend = .auto

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validationError: String? {
        guard !trimmedName.isEmpty else { return nil }
        do {
            _ = try OpenWindowPaths.validateComponentName(trimmedName)
        } catch {
            return error.localizedDescription
        }
        if model.bottles.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) {
            return "A bottle named '\(trimmedName)' already exists."
        }
        return nil
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty
            && validationError == nil
            && model.canRunWindowsProcesses
            && !model.hasActiveOperation
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Create New Bottle")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                TextField("Bottle Name", text: $name, prompt: Text("e.g. steam"))
                    .textFieldStyle(.roundedBorder)

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Picker("Windows Version", selection: $windowsVersion) {
                    ForEach(AppModel.supportedWindowsVersions, id: \.id) { item in
                        Text("\(item.label) (\(item.id))").tag(item.id)
                    }
                }

                Picker("Graphics Backend", selection: $graphicsBackend) {
                    ForEach(GraphicsBackend.allCases, id: \.self) { backend in
                        Text(model.backendPickerLabel(for: backend)).tag(backend)
                    }
                }

                if model.isAppTranslocated {
                    Label(
                        OpenWindowError.appTranslocated(bundlePath: model.translocationStatus.bundlePath).localizedDescription,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                } else if !model.canRunWindowsProcesses {
                    Label(
                        "Rosetta 2 and a valid Wine runtime are required to initialize a new bottle.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Create") {
                    let targetName = trimmedName
                    model.createBottle(
                        name: targetName,
                        windowsVersion: windowsVersion,
                        graphicsBackend: graphicsBackend
                    )
                    onCreated(targetName)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 440, height: 320)
    }
}

private struct RenameBottleSheet: View {
    @Bindable var model: AppModel
    let bottle: BottleConfig
    let onRenamed: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var newName: String
    @State private var isRenaming = false
    @State private var sheetError: String?

    init(model: AppModel, bottle: BottleConfig, onRenamed: @escaping (String) -> Void) {
        self.model = model
        self.bottle = bottle
        self.onRenamed = onRenamed
        _newName = State(initialValue: bottle.name)
    }

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validationError: String? {
        guard !trimmedName.isEmpty else { return "Bottle name cannot be empty." }
        do {
            _ = try OpenWindowPaths.validateComponentName(trimmedName)
        } catch {
            return error.localizedDescription
        }
        if trimmedName != bottle.name,
           model.bottles.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) {
            return "A bottle named '\(trimmedName)' already exists."
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Rename Bottle '\(bottle.name)'")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                if let sheetError {
                    Label(sheetError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }

                TextField("New Bottle Name", text: $newName)
                    .textFieldStyle(.roundedBorder)

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isRenaming)

                Button {
                    submitRename()
                } label: {
                    if isRenaming {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Rename")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isRenaming || validationError != nil || trimmedName == bottle.name)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 420, height: 230)
    }

    private func submitRename() {
        isRenaming = true
        sheetError = nil
        let targetName = trimmedName

        Task {
            do {
                try await model.renameBottle(from: bottle.name, to: targetName)
                isRenaming = false
                onRenamed(targetName)
                dismiss()
            } catch {
                isRenaming = false
                sheetError = error.localizedDescription
            }
        }
    }
}

private struct BottleLogsSheet: View {
    @Bindable var model: AppModel
    let bottle: BottleConfig

    @Environment(\.dismiss) private var dismiss

    @State private var logText = ""
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bottle Logs — \(bottle.name)")
                        .font(.headline)
                    if let logsDir = try? model.paths.bottleLogsDirectory(named: bottle.name) {
                        Text(logsDir.path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer()

                Button {
                    Task {
                        await loadLogs()
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(logText, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy Logs", systemImage: "doc.on.doc")
                }
                .disabled(logText.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            Group {
                if isLoading && logText.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading logs...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    ContentUnavailableView(
                        "Unable to Load Logs",
                        systemImage: "exclamationmark.triangle",
                        description: Text(loadError)
                    )
                } else if logText.isEmpty {
                    ContentUnavailableView(
                        "No Logs Yet",
                        systemImage: "doc.text",
                        description: Text("No log output has been written for '\(bottle.name)' yet.")
                    )
                } else {
                    ScrollView {
                        Text(logText)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text("Showing up to 500 recent lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 720, height: 520)
        .task {
            await loadLogs()
        }
    }

    private func loadLogs() async {
        isLoading = true
        loadError = nil
        copied = false
        do {
            logText = try await model.readBottleLogs(named: bottle.name, maxLines: 500)
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }
}
