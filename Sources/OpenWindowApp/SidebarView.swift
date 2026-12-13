import SwiftUI

struct SidebarView: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: Binding<SidebarTab?>(
            get: { model.selectedTab },
            set: { newValue in
                if let newValue {
                    model.selectedTab = newValue
                }
            }
        )) {
            Section("Open Window") {
                ForEach(SidebarTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.systemImage)
                        .tag(tab)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Divider()

                bottleSelectorSection

                Divider()

                runningStatusSection
            }
            .padding(12)
            .background(.regularMaterial)
        }
    }

    @ViewBuilder
    private var bottleSelectorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ACTIVE BOTTLE")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            if model.bottles.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox")
                        .foregroundStyle(.secondary)
                    Text("No bottles yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Picker(
                    "Active Bottle",
                    selection: Binding<String>(
                        get: { model.selectedBottleName ?? model.bottles.first?.name ?? "" },
                        set: { newName in
                            Task {
                                await model.selectBottle(named: newName)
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
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var runningStatusSection: some View {
        let activePIDs = model.activeBottleRunningPIDs
        let totalPIDs = model.totalRunningPIDCount
        let isRunning = model.isAnyBottleRunning

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RunningPulseDot(isRunning: isRunning)

                VStack(alignment: .leading, spacing: 1) {
                    if !activePIDs.isEmpty {
                        Text("Running")
                            .font(.subheadline.weight(.medium))
                        Text("\(activePIDs.count) PID\(activePIDs.count == 1 ? "" : "s") in '\(model.selectedBottleName ?? "")'")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if totalPIDs > 0 {
                        Text("Running")
                            .font(.subheadline.weight(.medium))
                        Text("\(totalPIDs) PID\(totalPIDs == 1 ? "" : "s") (\(model.runningBottleNames.joined(separator: ", ")))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Idle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("No Wine processes")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 0)
            }

            if isRunning {
                Button(role: .destructive) {
                    Task {
                        await model.forceQuitRunningTarget()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if model.isStoppingProcesses {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "xmark.octagon.fill")
                        }
                        Text(model.isStoppingProcesses ? "Stopping..." : "Force Quit")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(model.isStoppingProcesses)
            }
        }
    }
}

private struct RunningPulseDot: View {
    let isRunning: Bool

    var body: some View {
        ZStack {
            if isRunning {
                Circle()
                    .fill(Color.green.opacity(0.35))
                    .frame(width: 16, height: 16)
                    .phaseAnimator([false, true]) { content, expanded in
                        content
                            .scaleEffect(expanded ? 1.35 : 0.85)
                            .opacity(expanded ? 0.15 : 0.55)
                    } animation: { _ in
                        .easeInOut(duration: 1.0)
                    }

                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
            } else {
                Circle()
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
            }
        }
        .frame(width: 16, height: 16)
    }
}
