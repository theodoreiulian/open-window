import OpenWindowKit
import SwiftUI

struct GameSettingsSheet: View {
    @Bindable var model: AppModel
    let bottle: BottleConfig
    let game: SteamGame

    @Environment(\.dismiss) private var dismiss

    @State private var selectedBackend: GraphicsBackend?
    @State private var metalHUD: Bool?
    @State private var avx: Bool?
    @State private var msync: Bool?
    @State private var retina: Bool?
    @State private var argumentsText: String
    @State private var preservedDLLOverrides: [String: String]?
    @State private var preservedEnv: [String: String]?
    @State private var preservedAppendArguments: [String]?
    @State private var isSaving = false
    @State private var sheetErrorMessage: String?

    init(model: AppModel, bottle: BottleConfig, game: SteamGame) {
        self.model = model
        self.bottle = bottle
        self.game = game

        let existing = bottle.perGame[String(game.appID)]
            ?? bottle.perGame["steam:\(game.appID)"]
        _selectedBackend = State(initialValue: existing?.graphicsBackend)
        _metalHUD = State(initialValue: existing?.metalHUD)
        _avx = State(initialValue: existing?.avx)
        _msync = State(initialValue: existing?.msync)
        _retina = State(initialValue: existing?.retina)
        _argumentsText = State(initialValue: LaunchArgumentParser.format(existing?.arguments ?? []))
        _preservedDLLOverrides = State(initialValue: existing?.dllOverrides)
        _preservedEnv = State(initialValue: existing?.env)
        _preservedAppendArguments = State(initialValue: existing?.appendArguments)
    }

    private var compatEntry: CompatEntry? {
        model.compatEntry(forGameAppID: game.appID)
    }

    private var hasAnyOverrideInDraft: Bool {
        selectedBackend != nil
            || metalHUD != nil
            || avx != nil
            || msync != nil
            || retina != nil
            || !LaunchArgumentParser.parse(argumentsText).isEmpty
            || !(preservedDLLOverrides?.isEmpty ?? true)
            || !(preservedEnv?.isEmpty ?? true)
            || !(preservedAppendArguments?.isEmpty ?? true)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()

            Form {
                if let sheetErrorMessage {
                    Section {
                        Label(sheetErrorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                graphicsSection
                runtimeOptionsSection
                launchArgumentsSection
                compatDBSection
            }
            .formStyle(.grouped)

            Divider()

            footerBar
        }
        .frame(width: 560, height: 600)
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(game.name)
                    .font(.headline)
                    .lineLimit(1)
                Text("App ID \(game.appID) • Bottle '\(bottle.name)'")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var graphicsSection: some View {
        Section("Graphics") {
            Picker("Graphics Backend", selection: $selectedBackend) {
                Text("Auto (Follow Bottle: \(bottle.graphicsBackend.displayName))")
                    .tag(GraphicsBackend?.none)

                Divider()

                ForEach(GraphicsBackend.allCases, id: \.self) { backend in
                    Text(model.backendPickerLabel(for: backend))
                        .tag(Optional(backend))
                }
            }

            if let selectedBackend, let reason = model.backendUnavailableReason(selectedBackend) {
                Text("\(selectedBackend.displayName) is currently unavailable (\(reason)). At launch, Open Window falls back automatically.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Only settings the runtime hook applies inside the game's own processes are offered here.
    /// Steam starts the game, so Rosetta AVX, MSync and Retina Mode stay bottle settings; values
    /// stored earlier (for example with `ow game set`) are kept unchanged on save.
    private var runtimeOptionsSection: some View {
        Section("Display") {
            TriStateOverrideRow(
                title: "Metal HUD",
                inheritedLabel: inheritedDescription(compatValue: compatEntry?.metalHUD, bottleValue: bottle.metalHUD),
                selection: $metalHUD
            )

            Text("Rosetta AVX, MSync and Retina Mode apply to the whole bottle, because Steam starts the game.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var launchArgumentsSection: some View {
        Section("Launch Arguments") {
            TextField("Custom launch arguments (e.g. -windowed -noborder)", text: $argumentsText)
                .textFieldStyle(.roundedBorder)

            let parsed = LaunchArgumentParser.parse(argumentsText)
            if parsed.isEmpty {
                Text("Passed to the game when you start it from Open Window. Separate arguments with spaces or commas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Parsed \(parsed.count) argument\(parsed.count == 1 ? "" : "s"): \(parsed.joined(separator: "  |  "))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var compatDBSection: some View {
        Section("Compatibility Database (Read-Only)") {
            if let compatEntry {
                LabeledContent("Profile ID") {
                    Text(compatEntry.id)
                        .font(.system(.body, design: .monospaced))
                }

                if let notes = compatEntry.notes, !notes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(notes)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }

                if let backend = compatEntry.graphicsBackend {
                    LabeledContent("Recommended Backend", value: backend.displayName)
                }

                let recommendedFlags = formatCompatFlags(compatEntry)
                if !recommendedFlags.isEmpty {
                    LabeledContent("Recommended Flags", value: recommendedFlags)
                }

                if !compatEntry.arguments.isEmpty {
                    LabeledContent("Default Arguments") {
                        Text(compatEntry.arguments.joined(separator: " "))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }

                if !compatEntry.env.isEmpty {
                    LabeledContent("Environment Vars") {
                        Text(
                            compatEntry.env.keys.sorted()
                                .compactMap { key in
                                    compatEntry.env[key].map { "\(key)=\($0)" }
                                }
                                .joined(separator: ", ")
                        )
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    }
                }

                if !compatEntry.dllOverrides.isEmpty {
                    LabeledContent("DLL Overrides") {
                        Text(
                            compatEntry.dllOverrides.keys.sorted()
                                .compactMap { key in
                                    compatEntry.dllOverrides[key].map { "\(key)=\($0)" }
                                }
                                .joined(separator: "; ")
                        )
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    }
                }
            } else {
                Text("No matching CompatDB entry for App ID \(game.appID). Bottle defaults apply unless overridden above.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Button("Reset Game Overrides", role: .destructive) {
                resetDraft()
            }
            .disabled(!hasAnyOverrideInDraft || isSaving)

            Spacer()

            Button("Cancel", role: .cancel) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(isSaving)

            Button {
                saveAndDismiss()
            } label: {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("Save")
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(isSaving)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func inheritedDescription(compatValue: Bool?, bottleValue: Bool) -> String {
        if let compatValue {
            return "CompatDB: \(compatValue ? "On" : "Off")"
        }
        return "Bottle: \(bottleValue ? "On" : "Off")"
    }

    private func formatCompatFlags(_ entry: CompatEntry) -> String {
        var parts: [String] = []
        if let msync = entry.msync { parts.append("MSync \(msync ? "On" : "Off")") }
        if let avx = entry.avx { parts.append("AVX \(avx ? "On" : "Off")") }
        if let metalHUD = entry.metalHUD { parts.append("Metal HUD \(metalHUD ? "On" : "Off")") }
        if let retina = entry.retina { parts.append("Retina \(retina ? "On" : "Off")") }
        return parts.joined(separator: ", ")
    }

    private func resetDraft() {
        selectedBackend = nil
        metalHUD = nil
        avx = nil
        msync = nil
        retina = nil
        argumentsText = ""
        preservedDLLOverrides = nil
        preservedEnv = nil
        preservedAppendArguments = nil
    }

    private func saveAndDismiss() {
        isSaving = true
        sheetErrorMessage = nil

        let parsedArgs = LaunchArgumentParser.parse(argumentsText)
        let override = PerGameOverride(
            graphicsBackend: selectedBackend,
            msync: msync,
            avx: avx,
            metalHUD: metalHUD,
            retina: retina,
            dllOverrides: preservedDLLOverrides,
            env: preservedEnv,
            arguments: parsedArgs.isEmpty ? nil : parsedArgs,
            appendArguments: preservedAppendArguments
        )

        Task {
            do {
                try await model.savePerGameOverride(
                    bottleNamed: bottle.name,
                    appID: game.appID,
                    override: override
                )
                isSaving = false
                dismiss()
            } catch {
                isSaving = false
                sheetErrorMessage = error.localizedDescription
            }
        }
    }
}

private struct TriStateOverrideRow: View {
    let title: String
    let inheritedLabel: String
    @Binding var selection: Bool?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text("Default -> \(inheritedLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker(title, selection: $selection) {
                Text("Inherit").tag(Bool?.none)
                Text("On").tag(Optional(true))
                Text("Off").tag(Optional(false))
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 210)
        }
    }
}
