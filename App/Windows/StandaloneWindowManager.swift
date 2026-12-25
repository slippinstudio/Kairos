import AppKit

/// Owns and presents all standalone windows outside the menu bar popover.
@MainActor
final class StandaloneWindowManager {
    static let shared = StandaloneWindowManager()

    private var settingsWindowController: SettingsWindowController?
    private let networkToolWindowController = NetworkToolWindowController()
    private var sceneEditorWindowController: SceneEditorWindowController?

    private init() {}

    func configure(
        networkMonitor: NetworkMonitor,
        sceneStore: SceneStore,
        mihomoViewModel: MihomoViewModel,
        settingsViewModel: SettingsViewModel
    ) {
        settingsWindowController = SettingsWindowController(
            networkMonitor: networkMonitor,
            sceneStore: sceneStore,
            mihomoViewModel: mihomoViewModel,
            settingsViewModel: settingsViewModel
        )
        sceneEditorWindowController = SceneEditorWindowController(
            networkMonitor: networkMonitor,
            sceneStore: sceneStore
        )
    }

    func openSettings(category: SettingsCategory? = nil) {
        settingsWindowController?.present(category: category)
    }

    func openNetworkTool(_ tool: StandaloneNetworkTool) {
        networkToolWindowController.present(tool)
    }

    func openAppSceneEditor(draft: AppSceneEditorDraft) {
        sceneEditorWindowController?.presentAppSceneEditor(draft: draft)
    }

    func openDNSSceneEditor(draft: DNSSceneEditorDraft) {
        sceneEditorWindowController?.presentDNSSceneEditor(draft: draft)
    }
}
