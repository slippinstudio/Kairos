import SwiftUI

struct ContentView: View {
    @Environment(WindowCoordinator.self) private var windowCoordinator

    var body: some View {
        VStack(spacing: 0) {
            PopoverNavigationBar()

            selectedContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            InsetPanelDivider()

            HStack {
                Button {
                    windowCoordinator.hideMainWindow()
                    StandaloneWindowManager.shared.openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("设置"))
                .help("设置")

                Spacer(minLength: 0)

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("退出"))
                .help("退出")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.regularMaterial, for: .window)
        .buttonBorderShape(.capsule)
        .overlay(alignment: .top) {
            ToastOverlay().padding(.top, 46)
        }
        .onExitCommand {
            windowCoordinator.hideMainWindow()
        }
    }

    @ViewBuilder
    private var selectedContent: some View {
        switch windowCoordinator.selectedTab {
        case 6:
            NetworkMonitorView(sceneType: .dnsControl)
        case 1:
            NetworkToolsView()
        default:
            NetworkMonitorView(sceneType: .appControl)
        }
    }
}

#Preview {
    let monitor = NetworkMonitor()
    ContentView()
        .environment(monitor)
        .environment(SceneStore(networkMonitor: monitor))
        .environment(MihomoViewModel())
        .environment(SettingsViewModel())
        .environment(NetworkToolsViewModel())
        .environment(WindowCoordinator.forPreview())
}
