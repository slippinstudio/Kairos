import AppKit
import Observation
import SwiftUI

enum SettingsCategory: Int, CaseIterable, Identifiable {
    case general
    case services
    case dataSources
    case system
    case about

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: L10n.string("通用")
        case .services: L10n.string("服务")
        case .dataSources: L10n.string("数据源")
        case .system: L10n.string("系统")
        case .about: L10n.string("关于")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .services: "shippingbox"
        case .dataSources: "key"
        case .system: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }

    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("kairos-settings.\(rawValue)")
    }

    init?(toolbarItemIdentifier: NSToolbarItem.Identifier) {
        guard let category = Self.allCases.first(where: {
            $0.toolbarItemIdentifier == toolbarItemIdentifier
        }) else {
            return nil
        }
        self = category
    }
}

@MainActor
@Observable
final class SettingsWindowModel {
    var selectedCategory: SettingsCategory = .general
}

/// Replicates Alcove's native NSToolbar preference settings window.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model = SettingsWindowModel()
    private let settingsToolbar = NSToolbar(identifier: "kairos-settings")
    private let mihomoViewModel: MihomoViewModel
    private let settingsViewModel: SettingsViewModel

    init(
        networkMonitor: NetworkMonitor,
        sceneStore: SceneStore,
        mihomoViewModel: MihomoViewModel,
        settingsViewModel: SettingsViewModel
    ) {
        self.mihomoViewModel = mihomoViewModel
        self.settingsViewModel = settingsViewModel

        let rootView = SettingsView(windowModel: model)
            .environment(networkMonitor)
            .environment(sceneStore)
            .environment(mihomoViewModel)
            .environment(settingsViewModel)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hostingController
        window.setContentSize(NSSize(width: 540, height: 560))
        window.title = ""
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = false
        configureToolbar(for: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func selectCategory(_ category: SettingsCategory) {
        model.selectedCategory = category
        settingsToolbar.selectedItemIdentifier = category.toolbarItemIdentifier
    }

    func present(category: SettingsCategory? = nil) {
        guard let window else { return }
        if let category {
            selectCategory(category)
        }
        if !window.isVisible {
            window.center()
        }
        NSApplication.shared.activate()
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil else { return false }
        guard settingsViewModel.hasChanges else { return true }

        let alert = NSAlert()
        alert.messageText = L10n.string("存在未保存的修改")
        alert.informativeText = L10n.string("当前存在未保存的修改，关闭窗口前要如何处理？")
        let saveButton = alert.addButton(withTitle: L10n.string("保存"))
        saveButton.isEnabled = settingsViewModel.canSaveConfiguration && !mihomoViewModel.isLoading && !mihomoViewModel.isDownloading
        alert.addButton(withTitle: L10n.string("放弃修改"))
        alert.addButton(withTitle: L10n.string("取消"))

        alert.beginSheetModal(for: sender) { [weak self, weak sender] response in
            guard let self, let sender else { return }
            switch response {
            case .alertFirstButtonReturn:
                do {
                    try self.settingsViewModel.save()
                    self.mihomoViewModel.loadConfig()
                    self.mihomoViewModel.refreshStatus()
                    // close() bypasses windowShouldClose(_:), so no confirmation flag is needed.
                    sender.close()
                } catch {
                    Toast.error(error.localizedDescription)
                }
            case .alertSecondButtonReturn:
                self.settingsViewModel.reload()
                sender.close()
            default:
                break
            }
        }
        return false
    }

    private func configureToolbar(for window: NSWindow) {
        settingsToolbar.delegate = self
        settingsToolbar.displayMode = .iconAndLabel
        settingsToolbar.allowsUserCustomization = false
        settingsToolbar.autosavesConfiguration = false
        window.toolbarStyle = .preference
        window.toolbar = settingsToolbar
        window.titlebarSeparatorStyle = .none
        settingsToolbar.selectedItemIdentifier = model.selectedCategory.toolbarItemIdentifier
    }
}

extension SettingsWindowController: NSToolbarDelegate {
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsCategory.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let category = SettingsCategory(toolbarItemIdentifier: itemIdentifier) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = category.title
        item.paletteLabel = category.title
        item.toolTip = category.title
        item.image = NSImage(
            systemSymbolName: category.symbol,
            accessibilityDescription: category.title
        )?.withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        item.target = self
        item.action = #selector(selectToolbarCategory(_:))
        item.tag = category.rawValue
        item.isBordered = false
        return item
    }

    @objc private func selectToolbarCategory(_ sender: NSToolbarItem) {
        guard let category = SettingsCategory(rawValue: sender.tag) else { return }
        selectCategory(category)
    }
}
