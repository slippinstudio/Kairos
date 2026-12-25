import SwiftUI

@main
struct KairosApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // AppKit owns the retained popover and standalone windows; no default window is created at launch.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button(L10n.string("设置") + "…") {
                        WindowCoordinator.shared.hideMainWindow()
                        StandaloneWindowManager.shared.openSettings()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
                CommandGroup(replacing: .newItem) {}
                CommandGroup(replacing: .appTermination) {
                    Button(L10n.string("关闭")) {
                        if WindowCoordinator.shared.isPopoverShown {
                            WindowCoordinator.shared.hideMainWindow()
                        } else {
                            NSApp.keyWindow?.performClose(nil)
                        }
                    }
                    .keyboardShortcut("q", modifiers: .command)
                }
            }
    }
}
