import AppKit
import OpenWindowKit
import SwiftUI

@main
struct OpenWindowApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Open Window") {
            RootContentView(model: model)
                .frame(minWidth: 840, minHeight: 560)
        }
        .defaultSize(width: 1080, height: 720)
    }
}

private struct RootContentView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if model.isAppTranslocated {
                    AppTranslocationBannerView(status: model.translocationStatus)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    Divider()
                }

                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            model.setAppActive(NSApplication.shared.isActive)
            await model.bootstrap()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshTranslocationStatus()
            model.setAppActive(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.setAppActive(false)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                model.setAppActive(false)
            } else if newPhase == .active {
                model.setAppActive(NSApplication.shared.isActive)
            }
        }
        .alert(
            "Open Window Error",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        model.errorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                model.errorMessage = nil
            }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.selectedTab {
        case .library:
            LibraryView(model: model)
        case .bottles:
            BottlesView(model: model)
        case .settings:
            SettingsView(model: model)
        }
    }
}

private struct AppTranslocationBannerView: View {
    let status: AppTranslocationStatus

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.red)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("Open Window Is Running from a macOS App Translocation Path")
                    .font(.headline)
                    .foregroundStyle(.red)

                Text(status.userGuidance ?? AppTranslocation.guidanceMessage)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(status.bundlePath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)

                HStack(spacing: 10) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive) {
                        NSApplication.shared.terminate(nil)
                    } label: {
                        Label("Quit Open Window", systemImage: "power")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color.red.opacity(0.14), Color.orange.opacity(0.10)],
                startPoint: .leading,
                endPoint: .trailing
            ),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.45), lineWidth: 1.5)
        )
    }
}
