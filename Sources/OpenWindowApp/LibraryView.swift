import AppKit
import OpenWindowKit
import SwiftUI

struct LibraryView: View {
    @Bindable var model: AppModel
    @State private var selectedGameForSettings: SteamGame?

    private let columns = [
        GridItem(.adaptive(minimum: 250, maximum: 330), spacing: 16, alignment: .top)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let banner = model.statusBannerMessage {
                    StatusBannerView(message: banner) {
                        model.statusBannerMessage = nil
                    }
                }

                if model.isLaunchingSteam || model.steamLaunchMessage != nil {
                    SteamLaunchBannerView(
                        bottleName: model.launchingSteamBottleName ?? model.selectedBottleName,
                        message: model.steamLaunchMessage
                            ?? "Starting Steam — first launch self-updates from 32-bit (i386) to 64-bit (x86_64) and may take a minute.",
                        onDismiss: {
                            model.dismissSteamLaunchStatus()
                        }
                    )
                }

                if let install = model.activeSteamInstall, !model.needsOnboarding {
                    SteamInstallBannerView(
                        bottleName: install.bottle,
                        progress: install.progress,
                        isCancelling: model.isCancellingOperation,
                        onCancel: {
                            model.cancelActiveOperation()
                        }
                    )
                }

                if model.needsOnboarding {
                    OnboardingCardView(model: model)
                }

                if model.isSteamInstalled {
                    libraryContent
                } else if !model.needsOnboarding {
                    ContentUnavailableView(
                        "Steam Not Installed",
                        systemImage: "arrow.down.circle",
                        description: Text("Install Windows Steam in your active bottle to browse and launch games.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 260)
                }
            }
            .padding(20)
        }
        .navigationTitle("Library")
        .searchable(text: $model.gameSearchText, placement: .toolbar, prompt: "Search games")
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                if let bottleName = model.selectedBottleName {
                    HStack(spacing: 5) {
                        Image(systemName: "shippingbox.fill")
                            .font(.caption)
                        Text(bottleName)
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .help("Active bottle: \(bottleName)")
                }

                Button {
                    Task {
                        await model.refreshGames()
                    }
                } label: {
                    Label("Refresh Games", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoadingGames || model.selectedBottleName == nil)
                .help("Rescan installed Steam games in active bottle")

                Button {
                    Task {
                        await model.openSteam()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if model.isLaunchingSteam {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "play.desktopcomputer")
                        }
                        Text(model.isLaunchingSteam ? "Launching..." : "Open Steam")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    !model.canRunWindowsProcesses
                        || !model.isSteamInstalled
                        || model.isLaunchingSteam
                        || model.hasActiveOperation
                )
                .help("Launch the Windows Steam client inside the active bottle")
            }
        }
        .sheet(item: $selectedGameForSettings) { game in
            if let bottle = model.activeBottle {
                GameSettingsSheet(model: model, bottle: bottle, game: game)
            }
        }
    }

    @ViewBuilder
    private var libraryContent: some View {
        if model.isLoadingGames && model.games.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("Scanning Steam library...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 240)
        } else if model.games.isEmpty {
            ContentUnavailableView {
                Label("No Steam Games Installed", systemImage: "gamecontroller")
            } description: {
                Text("Open Steam to sign in and download Windows games into '\(model.selectedBottleName ?? "steam")', then click Refresh. First Steam launch self-updates from 32-bit (i386) to 64-bit (x86_64) and may take a minute.")
            } actions: {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await model.openSteam()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if model.isLaunchingSteam {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "play.desktopcomputer")
                            }
                            Text(model.isLaunchingSteam ? "Launching..." : "Open Steam")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canRunWindowsProcesses || model.isLaunchingSteam || model.hasActiveOperation)

                    Button("Refresh") {
                        Task {
                            await model.refreshGames()
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        } else if model.filteredGames.isEmpty {
            ContentUnavailableView.search(text: model.gameSearchText)
                .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Installed Games (\(model.filteredGames.count))")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.isLoadingGames {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(model.filteredGames) { game in
                        GameCardView(
                            model: model,
                            game: game,
                            hasOverride: hasCustomOverride(for: game),
                            onPlay: {
                                Task {
                                    await model.launchGame(game)
                                }
                            },
                            onOpenSettings: {
                                selectedGameForSettings = game
                            }
                        )
                    }
                }
            }
        }
    }

    private func hasCustomOverride(for game: SteamGame) -> Bool {
        model.activeBottle?.perGameOverride(exeName: nil, steamAppID: game.appID) != nil
    }
}

private struct GameCardView: View {
    @Bindable var model: AppModel
    let game: SteamGame
    let hasOverride: Bool
    let onPlay: () -> Void
    let onOpenSettings: () -> Void

    private var formattedSize: String {
        guard game.sizeOnDisk > 0 else { return "Size unavailable" }
        return ByteCountFormatter.string(
            fromByteCount: Int64(clamping: game.sizeOnDisk),
            countStyle: .file
        )
    }

    private var isLaunching: Bool {
        model.launchingGameIDs.contains(game.appID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GameHeaderArtworkView(model: model, game: game)
                .aspectRatio(460.0 / 215.0, contentMode: .fill)
                .clipped()

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(game.name)
                        .font(.headline)
                        .lineLimit(1)
                        .help(game.name)

                    HStack(spacing: 6) {
                        Text("App \(game.appID)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        Text(formattedSize)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if hasOverride {
                            Spacer(minLength: 0)
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                                .help("Custom per-game settings configured")
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button(action: onPlay) {
                        HStack(spacing: 6) {
                            if isLaunching {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "play.fill")
                            }
                            Text(isLaunching ? "Launching..." : "Play")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        !model.canRunWindowsProcesses
                            || !model.isSteamInstalled
                            || isLaunching
                            || model.hasActiveOperation
                    )

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(.bordered)
                    .help("Per-game settings for \(game.name)")
                    .disabled(model.activeBottle == nil)
                }
            }
            .padding(12)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
    }
}

private struct GameHeaderArtworkView: View {
    @Bindable var model: AppModel
    let game: SteamGame

    @State private var loadedImage: NSImage?

    var body: some View {
        ZStack {
            if let loadedImage {
                Image(nsImage: loadedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholderView
            }
        }
        .task(id: game.appID) {
            loadedImage = nil
            guard let url = await model.fetchHeaderImageURL(for: game.appID),
                  !Task.isCancelled
            else {
                return
            }
            if let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 {
                loadedImage = image
            }
        }
    }

    private var placeholderView: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.32),
                    Color.secondary.opacity(0.18)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 3) {
                Image(systemName: "gamecontroller.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)

                Text(game.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                Text("App ID \(game.appID)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }
}

private struct SteamLaunchBannerView: View {
    let bottleName: String?
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(bottleName.map { "Launching Steam in '\($0)'..." } ?? "Launching Steam...")
                    .font(.subheadline.weight(.semibold))

                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Dismiss launch notice")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }
}

private struct SteamInstallBannerView: View {
    let bottleName: String
    let progress: SteamInstallProgress
    let isCancelling: Bool
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Installing Steam in '\(bottleName)'")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isCancelling)
            }

            SteamInstallProgressView(progress: progress, isCancelling: isCancelling)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }
}

struct SteamInstallProgressView: View {
    let progress: SteamInstallProgress
    let isCancelling: Bool

    private var currentStage: SteamInstallStage {
        progress.stage
    }

    private var phaseBadgeTitle: String {
        if currentStage == .preparing {
            return "Preparing"
        }
        return progress.phase.displayTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(SteamInstallStage.visibleSteps, id: \.rawValue) { step in
                    stagePill(for: step)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(isCancelling ? "Cancelling..." : progress.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                Spacer(minLength: 8)

                if !isCancelling {
                    Text(phaseBadgeTitle)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }

                if let fraction = progress.fractionCompleted {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let fraction = progress.fractionCompleted {
                ProgressView(value: fraction, total: 1.0)
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        }
    }

    @ViewBuilder
    private func stagePill(for step: SteamInstallStage) -> some View {
        let isCompleted = progress.phase == .finished || currentStage.rawValue > step.rawValue
        let isCurrent = progress.phase != .finished && currentStage == step

        HStack(spacing: 5) {
            if isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            } else if isCurrent {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "circle")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Text(step.shortStepTitle)
                .font(.caption2.weight(isCurrent ? .semibold : .medium))
                .foregroundStyle(isCurrent ? .primary : (isCompleted ? .secondary : .tertiary))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            isCurrent ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05),
            in: Capsule()
        )
    }
}

private struct StatusBannerView: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text(message)
                .font(.subheadline)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
        )
    }
}
