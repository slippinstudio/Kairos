import AppKit
import SwiftUI

/// Single-instance standalone window for creating or editing a scene.
@MainActor
final class SceneEditorWindowController: NSObject, NSWindowDelegate {
    private let networkMonitor: NetworkMonitor
    private let sceneStore: SceneStore
    private var window: NSWindow?
    private var isDirty = false

    init(networkMonitor: NetworkMonitor, sceneStore: SceneStore) {
        self.networkMonitor = networkMonitor
        self.sceneStore = sceneStore
        super.init()
    }

    func presentAppSceneEditor(draft: AppSceneEditorDraft) {
        let title = draft.editingScene == nil ? L10n.string("添加场景") : L10n.string("编辑场景")
        confirmDiscardIfNeeded { [weak self] in
            guard let self else { return }
            let view = AppSceneEditorWindowView(
                initialDraft: draft,
                onDirtyChange: { [weak self] dirty in self?.isDirty = dirty },
                onCancel: { [weak self] in
                    self?.isDirty = false
                    self?.window?.close()
                },
                onSave: { [weak self] scene in
                    guard let self else { return }
                    try self.sceneStore.upsertAppScene(scene)
                    self.isDirty = false
                }
            )
            .environment(networkMonitor)
            present(title: title, content: AnyView(view), size: NSSize(width: 460, height: 540))
        }
    }

    func presentDNSSceneEditor(draft: DNSSceneEditorDraft) {
        let title = draft.editingScene == nil ? L10n.string("添加场景") : L10n.string("编辑场景")
        confirmDiscardIfNeeded { [weak self] in
            guard let self else { return }
            let view = DNSSceneEditorWindowView(
                initialDraft: draft,
                onDirtyChange: { [weak self] dirty in self?.isDirty = dirty },
                onCancel: { [weak self] in
                    self?.isDirty = false
                    self?.window?.close()
                },
                onSave: { [weak self] scene in
                    guard let self else { return }
                    try self.sceneStore.upsertDNSScene(scene)
                    self.isDirty = false
                }
            )
            .environment(networkMonitor)
            present(title: title, content: AnyView(view), size: NSSize(width: 460, height: 520))
        }
    }

    private func confirmDiscardIfNeeded(proceed: @escaping () -> Void) {
        guard let window, window.isVisible, isDirty else {
            proceed()
            return
        }
        guard window.attachedSheet == nil else {
            NSApplication.shared.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }

        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)

        let alert = NSAlert()
        alert.messageText = L10n.string("放弃当前未保存的场景编辑？")
        alert.addButton(withTitle: L10n.string("放弃并切换"))
        alert.addButton(withTitle: L10n.string("取消"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.isDirty = false
            proceed()
        }
    }

    private func present(title: String, content: AnyView, size: NSSize) {
        let targetWindow: NSWindow
        if let existing = window {
            targetWindow = existing
        } else {
            let newWindow = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            newWindow.isReleasedWhenClosed = false
            newWindow.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            newWindow.standardWindowButton(.miniaturizeButton)?.isHidden = true
            newWindow.standardWindowButton(.zoomButton)?.isHidden = true
            newWindow.delegate = self
            window = newWindow
            targetWindow = newWindow
        }

        isDirty = false
        targetWindow.title = title
        targetWindow.contentViewController = NSHostingController(rootView: content)
        targetWindow.setContentSize(size)
        if !targetWindow.isVisible {
            targetWindow.center()
        }
        NSApplication.shared.activate()
        targetWindow.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil else { return false }
        guard isDirty else { return true }

        let alert = NSAlert()
        alert.messageText = L10n.string("放弃当前未保存的场景编辑？")
        alert.addButton(withTitle: L10n.string("放弃修改"))
        alert.addButton(withTitle: L10n.string("取消"))
        alert.beginSheetModal(for: sender) { [weak self, weak sender] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.isDirty = false
            sender?.close()
        }
        return false
    }
}

private struct AppSceneEditorWindowView: View {
    @State private var draft: AppSceneEditorDraft
    private let initialDraft: AppSceneEditorDraft
    let onDirtyChange: (Bool) -> Void
    let onCancel: () -> Void
    let onSave: (NetworkScene) throws -> Void

    init(
        initialDraft: AppSceneEditorDraft,
        onDirtyChange: @escaping (Bool) -> Void,
        onCancel: @escaping () -> Void,
        onSave: @escaping (NetworkScene) throws -> Void
    ) {
        _draft = State(initialValue: initialDraft)
        self.initialDraft = initialDraft
        self.onDirtyChange = onDirtyChange
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        SceneConfigSheet(draft: $draft, onCancel: onCancel, onSave: onSave)
            .buttonBorderShape(.capsule)
            .onChange(of: draft) { _, newValue in
                onDirtyChange(newValue != initialDraft)
            }
            .overlay(alignment: .top) {
                ToastOverlay().padding(.top, 10)
            }
    }
}

private struct DNSSceneEditorWindowView: View {
    @State private var draft: DNSSceneEditorDraft
    private let initialDraft: DNSSceneEditorDraft
    let onDirtyChange: (Bool) -> Void
    let onCancel: () -> Void
    let onSave: (DNSScene) throws -> Void

    init(
        initialDraft: DNSSceneEditorDraft,
        onDirtyChange: @escaping (Bool) -> Void,
        onCancel: @escaping () -> Void,
        onSave: @escaping (DNSScene) throws -> Void
    ) {
        _draft = State(initialValue: initialDraft)
        self.initialDraft = initialDraft
        self.onDirtyChange = onDirtyChange
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        DNSSceneConfigSheet(draft: $draft, onCancel: onCancel, onSave: onSave)
            .buttonBorderShape(.capsule)
            .onChange(of: draft) { _, newValue in
                onDirtyChange(newValue != initialDraft)
            }
            .overlay(alignment: .top) {
                ToastOverlay().padding(.top, 10)
            }
    }
}
