import AppKit
import OpenWindowKit
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel

    @State private var d3dmetalVersionInput = ""
    @State private var isConfirmingUninstallAll = false
    @State private var isConfirmingClearCaches = false

    var body: some View {
        Form {
            runtimeSection
            d3dmetalSection
            storageSection
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .task {
            await model.refreshFootprint()
        }
        .confirmationDialog(
            "Remove All Open Window Data?",
            isPresented: $isConfirmingUninstallAll,
            titleVisibility: .visible
        ) {
            Button("Remove All Open Window Data", role: .destructive) {
                Task {
                    await model.uninstallAllData()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let total = model.footprintReport.map {
                ByteCountFormatter.string(fromByteCount: Int64(clamping: $0.totalBytes), countStyle: .file)
            } ?? "all stored data"
            Text("This stops any running Wine processes and permanently deletes Application Support (all bottles, imported D3DMetal, user compat overrides, settings), Caches, and Logs (\(total)). To remove the app itself, drag Open Window.app to Trash.")
        }
        .confirmationDialog(
            "Clear Caches and Logs?",
            isPresented: $isConfirmingClearCaches,
            titleVisibility: .visible
        ) {
            Button("Clear Caches and Logs", role: .destructive) {
                Task {
                    await model.clearCachesAndLogs()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes cached downloads, Steam header images, shader caches, and Wine logs. Your bottles and D3DMetal imports are kept.")
        }
    }

    // MARK: - Runtime Section

    private var runtimeSection: some View {
        Section("Runtime") {
            rosettaStatusRow

            if let runtime = model.runtime {
                LabeledContent("Source", value: runtime.source.displayName)

                LabeledContent("Manifest Version") {
                    let arch = runtime.manifest.arch ?? "x86_64"
                    if let builtAt = runtime.manifest.builtAt, !builtAt.isEmpty {
                        Text("\(runtime.manifest.version) (\(arch), built \(builtAt))")
                    } else {
                        Text("\(runtime.manifest.version) (\(arch))")
                    }
                }

                LabeledContent("Runtime Root") {
                    HStack(spacing: 8) {
                        Text(runtime.rootURL.path)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)

                        Button("Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([runtime.rootURL])
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent("Available Backends") {
                    HStack(spacing: 6) {
                        ForEach(model.availableGraphicsBackends, id: \.self) { backend in
                            Text(backend.displayName)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                }

                runtimeComponentsTable(runtime.manifest.components)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Wine runtime not detected", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(model.runtimeErrorMessage ?? "No runtime found in OW_RUNTIME or Contents/Resources/runtime.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            HStack {
                Spacer()
                Button("Refresh Runtime & Rosetta") {
                    model.refreshRuntime()
                    model.refreshD3DMetal()
                    Task {
                        await model.refreshRosetta()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var rosettaStatusRow: some View {
        LabeledContent("Rosetta 2") {
            if let status = model.rosettaStatus {
                HStack(spacing: 6) {
                    if !status.isAppleSilicon {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Intel Mac (Native x86_64)")
                    } else if status.isRosettaAvailable {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(status.isCurrentProcessTranslated ? "Available (App Translated)" : "Apple Silicon — Ready")
                    } else {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                        Text("Missing — run: softwareupdate --install-rosetta")
                    }
                }
            } else {
                Text(model.isCheckingRosetta ? "Checking..." : "Unknown")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func runtimeComponentsTable(_ components: [RuntimeComponent]) -> some View {
        let rows = components.enumerated().map { index, comp in
            RuntimeComponentRow(
                id: "\(index)-\(comp.name)",
                name: comp.name,
                version: comp.version,
                license: comp.license ?? "—",
                sha256: comp.sha256 ?? "—"
            )
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("Runtime Components (\(rows.count))")
                .font(.subheadline.weight(.medium))

            if rows.isEmpty {
                Text("No component metadata listed in manifest.json.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let tableHeight = CGFloat(min(max(rows.count, 1), 6) * 28 + 34)
                Table(rows) {
                    TableColumn("Component", value: \.name)
                        .width(min: 100, ideal: 130)
                    TableColumn("Version", value: \.version)
                        .width(min: 80, ideal: 100)
                    TableColumn("License", value: \.license)
                        .width(min: 70, ideal: 90)
                    TableColumn("SHA-256") { row in
                        Text(row.sha256)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(row.sha256)
                    }
                }
                .tableStyle(.bordered)
                .frame(minHeight: tableHeight, maxHeight: 220)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Apple D3DMetal Section

    private var d3dmetalSection: some View {
        Section("Apple D3DMetal") {
            Label(
                "Apple D3DMetal is Apple-licensed proprietary software and is never bundled or redistributed by Open Window. Import it directly from your own Apple Game Porting Toolkit (GPTK) download (containing external/ and wine/, lib/, or redist/lib/).",
                systemImage: "info.circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if model.d3dmetalComponents.isEmpty {
                Text("No D3DMetal versions imported yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.d3dmetalComponents.enumerated()), id: \.element.version) { index, component in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("D3DMetal \(component.version)")
                                    .font(.body.weight(.medium))

                                if index == 0 {
                                    Text("Active")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.green)
                                }
                            }

                            Text(component.rootURL.path)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if let sharedLib = component.d3dSharedLibraryURL {
                                Text("Shared lib: \(sharedLib.lastPathComponent)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        Spacer()

                        Button("Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([component.rootURL])
                        }
                        .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 10) {
                TextField(
                    "Optional version label (auto-detected if blank)",
                    text: $d3dmetalVersionInput
                )
                .textFieldStyle(.roundedBorder)

                Button("Import D3DMetal...") {
                    chooseAndImportD3DMetal()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Storage & Uninstall Section

    private var storageSection: some View {
        Section("Uninstall & Storage") {
            if let report = model.footprintReport {
                ForEach(report.items, id: \.path) { item in
                    LabeledContent(item.name) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(
                                item.exists
                                    ? ByteCountFormatter.string(
                                        fromByteCount: Int64(clamping: item.sizeBytes),
                                        countStyle: .file
                                    )
                                    : "Not created"
                            )
                            .font(.body.monospacedDigit())
                            .foregroundStyle(item.exists ? .primary : .secondary)

                            Text(item.path)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                LabeledContent("Total Footprint") {
                    Text(
                        ByteCountFormatter.string(
                            fromByteCount: Int64(clamping: report.totalBytes),
                            countStyle: .file
                        )
                    )
                    .font(.headline.monospacedDigit())
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Calculating disk usage...")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button("Refresh Storage") {
                    Task {
                        await model.refreshFootprint()
                    }
                }
                .disabled(model.isLoadingFootprint)

                Button("Clear Caches & Logs") {
                    isConfirmingClearCaches = true
                }
                .disabled(model.hasActiveOperation)

                Spacer()

                Button("Remove all Open Window data...", role: .destructive) {
                    isConfirmingUninstallAll = true
                }
                .disabled(model.hasActiveOperation)
            }
        }
    }

    @MainActor
    private func chooseAndImportD3DMetal() {
        let panel = NSOpenPanel()
        panel.title = "Import Apple D3DMetal"
        panel.message = "Select an extracted Apple Game Porting Toolkit directory (containing external/ & wine/, lib/, or redist/lib/)."
        panel.prompt = "Import D3DMetal"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return
        }

        let versionOverride = d3dmetalVersionInput
        Task {
            await model.importD3DMetal(from: selectedURL, version: versionOverride)
            d3dmetalVersionInput = ""
        }
    }
}

private struct RuntimeComponentRow: Identifiable, Sendable {
    let id: String
    let name: String
    let version: String
    let license: String
    let sha256: String
}
