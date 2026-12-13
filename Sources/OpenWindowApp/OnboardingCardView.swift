import AppKit
import OpenWindowKit
import SwiftUI

struct OnboardingCardView: View {
    @Bindable var model: AppModel
    @State private var copiedRosettaCommand = false

    private let rosettaInstallCommand = "softwareupdate --install-rosetta"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Set Up Windows Steam")
                        .font(.title3.weight(.semibold))
                    Text("Complete these steps to run x86_64 Windows Steam and games inside an isolated bottle.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                rosettaRow
                runtimeRow
                bottleRow
                steamRow
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    // MARK: - Step 1: Rosetta 2

    @ViewBuilder
    private var rosettaRow: some View {
        let state: ChecklistStepState = {
            if model.isCheckingRosetta && model.rosettaStatus == nil {
                return .loading
            }
            guard let status = model.rosettaStatus else {
                return .warning
            }
            if !status.isAppleSilicon || status.isRosettaAvailable {
                return .ready
            }
            return .actionNeeded
        }()

        ChecklistStepRow(
            number: 1,
            title: "Rosetta 2 (x86_64 Translation)",
            state: state
        ) {
            if let status = model.rosettaStatus {
                if !status.isAppleSilicon {
                    Text("Intel Mac detected — native x86_64 execution available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if status.isRosettaAvailable {
                    Text("Apple Silicon detected — Rosetta 2 is installed and ready.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Apple Silicon requires Rosetta 2 to run Wine. Run this command in Terminal, then click Re-check:")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Text(rosettaInstallCommand)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                            Button(copiedRosettaCommand ? "Copied" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(rosettaInstallCommand, forType: .string)
                                copiedRosettaCommand = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            } else {
                Text("Checking system architecture and Rosetta 2 availability...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } trailing: {
            Button("Re-check") {
                Task {
                    await model.refreshRosetta()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.isCheckingRosetta)
        }
    }

    // MARK: - Step 2: Wine Runtime

    @ViewBuilder
    private var runtimeRow: some View {
        let state: ChecklistStepState = model.runtime != nil ? .ready : .actionNeeded

        ChecklistStepRow(
            number: 2,
            title: "Wine Runtime",
            state: state
        ) {
            if let runtime = model.runtime {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Version \(runtime.manifest.version) (\(runtime.source.displayName))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(runtime.rootURL.path)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Wine runtime has not been built or embedded yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Embed it at Contents/Resources/runtime or launch with OW_RUNTIME pointing to a built runtime tree.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if let runtimeError = model.runtimeErrorMessage {
                        Text(runtimeError)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
            }
        } trailing: {
            Button("Re-check") {
                model.refreshRuntime()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Step 3: Bottle

    @ViewBuilder
    private var bottleRow: some View {
        let isCreatingBottle: String? = {
            if case let .creatingBottle(_, message) = model.activeOperation {
                return message
            }
            return nil
        }()

        let state: ChecklistStepState = {
            if isCreatingBottle != nil {
                return .loading
            }
            return model.bottles.isEmpty ? .actionNeeded : .ready
        }()

        ChecklistStepRow(
            number: 3,
            title: "Wine Bottle",
            state: state
        ) {
            if let message = isCreatingBottle {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.isCancellingOperation ? "Cancelling and cleaning up..." : message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            } else if model.bottles.isEmpty {
                Text("Create an isolated Windows 10 bottle named 'steam' (host / is unmapped; no Z: drive).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text("Active bottle:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(
                        "Bottle",
                        selection: Binding<String>(
                            get: { model.selectedBottleName ?? model.bottles.first?.name ?? "" },
                            set: { newValue in
                                Task {
                                    await model.selectBottle(named: newValue)
                                }
                            }
                        )
                    ) {
                        ForEach(model.bottles) { bottle in
                            Text(bottle.name).tag(bottle.name)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }
            }
        } trailing: {
            if isCreatingBottle != nil {
                Button("Cancel", role: .cancel) {
                    model.cancelActiveOperation()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isCancellingOperation)
            } else if model.bottles.isEmpty {
                Button("Create 'steam' Bottle") {
                    model.createBottle(name: "steam")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canRunWindowsProcesses || model.hasActiveOperation)
            } else {
                Button("Manage") {
                    model.selectedTab = .bottles
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Step 4: Install Steam

    @ViewBuilder
    private var steamRow: some View {
        let installProgress: SteamInstallProgress? = {
            if case let .installingSteam(_, progress) = model.activeOperation {
                return progress
            }
            return nil
        }()

        let state: ChecklistStepState = {
            if installProgress != nil {
                return .loading
            }
            if model.isSteamInstalled {
                return .ready
            }
            return .actionNeeded
        }()

        ChecklistStepRow(
            number: 4,
            title: "Windows Steam Client",
            state: state
        ) {
            if let progress = installProgress {
                SteamInstallProgressView(
                    progress: progress,
                    isCancelling: model.isCancellingOperation
                )
            } else if model.isSteamInstalled {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Steam is installed in bottle '\(model.selectedBottleName ?? "")'. First launch self-updates from 32-bit (i386) to 64-bit (x86_64) and may take a minute.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if model.isLaunchingSteam, model.launchingSteamBottleName == model.selectedBottleName {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(model.steamLaunchMessage ?? "Launching Steam — self-updating from 32-bit (i386) to 64-bit (x86_64) may take a minute...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let bottleName = model.selectedBottleName {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Downloads and silently installs Microsoft VC++ 2015–2022 (x86 & x64) prerequisites, then downloads Valve's SteamSetup.exe over HTTPS, verifies its signature, and runs silent setup (SteamSetup.exe /S) in '\(bottleName)'.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("First launch self-updates Steam from 32-bit (i386) to 64-bit (x86_64) and may take a minute.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Create or select a bottle first, then silently install Microsoft VC++ 2015–2022 (x86 & x64) prerequisites followed by Steam (SteamSetup.exe /S).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("First launch self-updates Steam from 32-bit (i386) to 64-bit (x86_64) and may take a minute.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        } trailing: {
            if installProgress != nil {
                Button("Cancel", role: .cancel) {
                    model.cancelActiveOperation()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isCancellingOperation)
            } else if model.isSteamInstalled {
                Button {
                    Task {
                        await model.openSteam()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if model.isLaunchingSteam {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(model.isLaunchingSteam ? "Launching..." : "Open Steam")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canRunWindowsProcesses || model.isLaunchingSteam || model.hasActiveOperation)
            } else {
                Button("Install Steam") {
                    if let bottleName = model.selectedBottleName {
                        model.installSteam(inBottle: bottleName)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canRunWindowsProcesses || model.selectedBottleName == nil || model.hasActiveOperation)
            }
        }
    }
}

private enum ChecklistStepState {
    case ready
    case actionNeeded
    case warning
    case loading
}

private struct ChecklistStepRow<Content: View, Trailing: View>: View {
    let number: Int
    let title: String
    let state: ChecklistStepState
    @ViewBuilder let content: () -> Content
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon
                .frame(width: 22, height: 22)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text("\(number). \(title)")
                    .font(.subheadline.weight(.semibold))
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch state {
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
        case .actionNeeded:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
        case .warning:
            Image(systemName: "questionmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
        case .loading:
            ProgressView()
                .controlSize(.small)
        }
    }
}
