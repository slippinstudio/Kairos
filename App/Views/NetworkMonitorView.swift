//
//  NetworkMonitorView.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/25.
//

import SwiftUI

struct AppSceneEditorDraft: Equatable {
    var editingScene: NetworkScene?
    var name: String = ""
    var routerIP: String = ""
    var routerMAC: String = ""
    var controlApps: [String] = []

    init(scene: NetworkScene? = nil) {
        self.editingScene = scene
        if let scene {
            self.name = scene.name
            self.routerIP = scene.routerIP
            self.routerMAC = scene.routerMAC
            self.controlApps = scene.controlApps
        }
    }
}

struct DNSSceneEditorDraft: Equatable {
    var editingScene: DNSScene?
    var name: String = ""
    var routerIP: String = ""
    var routerMAC: String = ""
    var primaryDNS: String = ""
    var secondaryDNS: String = ""

    init(scene: DNSScene? = nil) {
        self.editingScene = scene
        if let scene {
            self.name = scene.name
            self.routerIP = scene.routerIP
            self.routerMAC = scene.routerMAC
            self.primaryDNS = scene.primaryDNS
            self.secondaryDNS = scene.secondaryDNS
        }
    }
}

struct NetworkMonitorView: View {
    @Environment(NetworkMonitor.self) private var networkMonitor
    @Environment(SceneStore.self) private var sceneStore
    @Environment(WindowCoordinator.self) private var windowCoordinator

    enum SceneType {
        case appControl
        case dnsControl
    }

    @State private var dnsManager = DNSManager.shared
    @State private var showHelperNotInstalledAlert = false

    let sceneType: SceneType

    private var activeSceneLoadError: String? {
        sceneType == .appControl ? sceneStore.appSceneLoadError : sceneStore.dnsSceneLoadError
    }

    var body: some View {
        KairosScrollView {
            VStack(alignment: .leading, spacing: 12) {
                currentNetworkSection

                if let activeSceneLoadError {
                    PanelSection(sceneSectionTitle) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(activeSceneLoadError)
                                .font(.callout)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                            Button("重试") {
                                sceneStore.loadScenes()
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                        }
                    }
                } else {
                    sceneSection
                }
            }
            .padding(14)
        }
        .onAppear {
            windowCoordinator.resetContentSize()
            refreshCurrentDNS()
        }
        .alert("Helper 未安装", isPresented: $showHelperNotInstalledAlert) {
            Button("前往设置") {
                windowCoordinator.hideMainWindow()
                StandaloneWindowManager.shared.openSettings(category: .system)
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("DNS 管理功能需要安装 Helper Tool，请前往设置页面安装。")
        }
    }

    private var sceneSectionTitle: LocalizedStringKey {
        sceneType == .appControl ? "应用控制" : "DNS 控制"
    }

    private var currentNetworkSection: some View {
        PanelSection("当前网络") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                PanelKeyValueRow(label: "网络名称", value: currentNetworkName)
                PanelKeyValueRow(label: "网关 IP", value: networkMonitor.currentRouterIP, usesMonospacedDigits: true)
                if sceneType == .appControl {
                    PanelKeyValueRow(label: "网关 MAC", value: networkMonitor.currentRouterMAC, usesMonospacedDigits: true)
                } else {
                    PanelKeyValueRow(label: "DNS", value: currentDNSDescription, usesMonospacedDigits: true)
                }
            }
        }
    }

    private var sceneSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(sceneSectionTitle)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 0)

                Button {
                    openEditor(for: nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.mini)
                .accessibilityLabel(Text("添加"))
                .help("添加")
                .disabled(activeSceneLoadError != nil)
            }

            if sceneType == .appControl {
                appSceneList
            } else {
                dnsSceneList
            }
        }
    }

    private var appSceneList: some View {
        Group {
            if sceneStore.appScenes.isEmpty {
                Text("暂无配置的场景")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 8) {
                    ForEach(sceneStore.appScenes) { scene in
                        SceneCard(
                            scene: Binding(get: { scene }, set: { updatedScene in
                                saveWithFeedback { try sceneStore.updateAppScene(updatedScene) }
                            }),
                            isMatched: scene.isEnabled && networkMonitor.matchedScenes.contains { $0.id == scene.id },
                            onEdit: {
                                windowCoordinator.hideMainWindow()
                                StandaloneWindowManager.shared.openAppSceneEditor(draft: AppSceneEditorDraft(scene: scene))
                            },
                            onDelete: {
                                saveWithFeedback { try sceneStore.deleteAppScene(id: scene.id) }
                            }
                        )
                    }
                }
            }
        }
    }

    private var dnsSceneList: some View {
        Group {
            if sceneStore.dnsScenes.isEmpty {
                Text("暂无配置的场景")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 8) {
                    ForEach(sceneStore.dnsScenes) { scene in
                        let isMatched = scene.isEnabled && networkMonitor.currentMatchedDNSScene?.id == scene.id
                        DNSSceneCard(
                            scene: Binding(get: { scene }, set: { updatedScene in
                                saveWithFeedback { try sceneStore.updateDNSScene(updatedScene) }
                            }),
                            isMatched: isMatched,
                            isShadowed: isShadowedDNSScene(scene),
                            applicationStatus: isMatched ? networkMonitor.dnsApplicationStatus : .idle,
                            onEdit: {
                                windowCoordinator.hideMainWindow()
                                StandaloneWindowManager.shared.openDNSSceneEditor(draft: DNSSceneEditorDraft(scene: scene))
                            },
                            onDelete: {
                                saveWithFeedback { try sceneStore.deleteDNSScene(id: scene.id) }
                            },
                            onRetry: {
                                networkMonitor.retryCurrentDNSScene()
                            },
                            onHelperNotInstalled: {
                                showHelperNotInstalledAlert = true
                            }
                        )
                    }
                }
            }
        }
    }

    private func openEditor(for _: Void?) {
        windowCoordinator.hideMainWindow()
        if sceneType == .appControl {
            StandaloneWindowManager.shared.openAppSceneEditor(draft: AppSceneEditorDraft())
        } else {
            StandaloneWindowManager.shared.openDNSSceneEditor(draft: DNSSceneEditorDraft())
        }
    }

    private var currentNetworkName: String {
        guard !networkMonitor.activeNetworks.isEmpty else { return "-" }
        return networkMonitor.activeNetworks.map(\.displayName).joined(separator: " · ")
    }

    private var currentDNSDescription: String {
        let servers = [dnsManager.currentPrimaryDNS, dnsManager.currentSecondaryDNS]
            .filter { $0 != "-" }
        return servers.isEmpty ? "-" : servers.joined(separator: " · ")
    }

    private func isShadowedDNSScene(_ scene: DNSScene) -> Bool {
        guard scene.isEnabled else { return false }
        guard let firstMatch = sceneStore.dnsScenes.first(where: { candidate in
            candidate.isEnabled &&
                candidate.routerIP == scene.routerIP &&
                candidate.routerMAC.caseInsensitiveCompare(scene.routerMAC) == .orderedSame
        }) else {
            return false
        }
        return firstMatch.id != scene.id
    }

    private func saveWithFeedback(_ save: () throws -> Void) {
        do { try save() } catch { Toast.error(error.localizedDescription) }
    }

    private func refreshCurrentDNS() {
        guard let firstNetwork = networkMonitor.activeNetworks.first else {
            return
        }
        dnsManager.getCurrentDNS(interface: firstNetwork.displayName) { _ in }
    }
}
