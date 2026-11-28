import SwiftUI

struct ContentView: View {
    @Environment(WindowCoordinator.self) private var windowCoordinator
    @State private var appSceneDraft: AppSceneEditorDraft?
    @State private var dnsSceneDraft: DNSSceneEditorDraft?
    @State private var exitHandler = PopoverExitHandler()

    var body: some View {
        selectedContent
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
            .buttonBorderShape(.capsule)
            .environment(\.popoverExitHandler, exitHandler)
            .overlay(alignment: .top) {
                ToastOverlay().padding(.top, PopoverPageHeader<EmptyView>.height + 8)
            }
            .onExitCommand {
                if !exitHandler.handleExit() {
                    windowCoordinator.hideMainWindow()
                }
            }
    }

    @ViewBuilder
    private var selectedContent: some View {
        switch windowCoordinator.selectedTab {
        case 6:
            NetworkMonitorView(
                sceneType: .dnsControl,
                appSceneDraft: $appSceneDraft,
                dnsSceneDraft: $dnsSceneDraft
            )
        case 1:
            NetworkToolsView()
        case 4:
            SettingsView()
        case 5:
            AboutView()
                .safeAreaInset(edge: .top, spacing: 0) { PopoverNavigationBar { EmptyView() } }
        default:
            NetworkMonitorView(
                sceneType: .appControl,
                appSceneDraft: $appSceneDraft,
                dnsSceneDraft: $dnsSceneDraft
            )
        }
    }
}

#Preview {
    ContentView()
        .environment(NetworkMonitor())
        .environment(MihomoViewModel())
        .environment(SettingsViewModel())
        .environment(NetworkToolsViewModel())
        .environment(WindowCoordinator.forPreview())
}
