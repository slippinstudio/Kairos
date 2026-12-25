import AppKit

@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let onToggle: () -> Void

    init(onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureButton()
    }

    var button: NSStatusBarButton {
        guard let button = statusItem.button else {
            preconditionFailure("NSStatusItem must provide a status bar button")
        }
        return button
    }

    private func configureButton() {
        guard let button = statusItem.button else {
            preconditionFailure("NSStatusItem must provide a status bar button")
        }

        button.image = NSImage(systemSymbolName: "wifi.router", accessibilityDescription: "Kairos")
        button.image?.isTemplate = true
        button.toolTip = "Kairos"
        button.target = self
        button.action = #selector(handleStatusItemClick)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func handleStatusItemClick() {
        onToggle()
    }
}
