import AppKit
import SwiftUI

/// Keeps native popover chrome outside the SwiftUI layout and size constraints.
@MainActor
final class PopoverContentViewController<Content: View>: NSViewController {
    private let hostingController: NSHostingController<Content>
    private let onSafeAreaInsetsChange: (() -> Void)?
    private var lastSafeAreaInsets = NSEdgeInsets()

    init(rootView: Content, onSafeAreaInsetsChange: (() -> Void)? = nil) {
        hostingController = NSHostingController(rootView: rootView)
        self.onSafeAreaInsetsChange = onSafeAreaInsetsChange
        // The popover owns sizing; SwiftUI must not constrain or resize its window.
        hostingController.sizingOptions = []
        // The child is already constrained to the native safe area below.
        hostingController.safeAreaRegions = []
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = PopoverBackgroundView()
        addChild(hostingController)
        let content = hostingController.view
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            content.topAnchor.constraint(equalTo: safeArea.topAnchor),
            content.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor)
        ])
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        // NSPopover detaches the view when closed without triggering a final layout pass.
        lastSafeAreaInsets = NSEdgeInsets()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        notifySafeAreaInsetsIfChanged()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        notifySafeAreaInsetsIfChanged()
    }

    private func notifySafeAreaInsetsIfChanged() {
        guard view.window != nil else { return }
        let insets = view.safeAreaInsets
        if insets.top != lastSafeAreaInsets.top
            || insets.bottom != lastSafeAreaInsets.bottom
            || insets.left != lastSafeAreaInsets.left
            || insets.right != lastSafeAreaInsets.right {
            lastSafeAreaInsets = insets
            onSafeAreaInsetsChange?()
        }
    }
}

private final class PopoverBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}
