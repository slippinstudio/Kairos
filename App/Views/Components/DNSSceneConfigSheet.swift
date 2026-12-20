//
//  DNSSceneConfigSheet.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/25.
//  Updated by SlippinDylan on 2026/01/08 - 修复滚动问题，Form 改为 VStack
//

import SwiftUI

struct DNSSceneConfigSheet: View {
    @Environment(NetworkMonitor.self) private var networkMonitor
    @Environment(WindowCoordinator.self) private var windowCoordinator
    @Binding var draft: DNSSceneEditorDraft

    let onCancel: () -> Void
    let onSave: (DNSScene) throws -> Void

    private var isEditing: Bool {
        draft.editingScene != nil
    }

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRouterIP: String {
        draft.routerIP.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRouterMAC: String {
        draft.routerMAC.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedPrimaryDNS: String {
        draft.primaryDNS.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedSecondaryDNS: String {
        draft.secondaryDNS.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isRouterIPInvalid: Bool {
        !trimmedRouterIP.isEmpty && !NetworkValidator.isValidIPv4(trimmedRouterIP)
    }

    private var isRouterMACInvalid: Bool {
        !trimmedRouterMAC.isEmpty && !NetworkValidator.isValidMAC(trimmedRouterMAC)
    }

    private var isPrimaryDNSInvalid: Bool {
        !trimmedPrimaryDNS.isEmpty && !NetworkValidator.isValidIP(trimmedPrimaryDNS)
    }

    private var isSecondaryDNSInvalid: Bool {
        !trimmedSecondaryDNS.isEmpty && !NetworkValidator.isValidIP(trimmedSecondaryDNS)
    }

    private var confirmedGateway: (ip: String, mac: String)? {
        if case let .confirmed(ip, mac) = networkMonitor.gatewayIdentity {
            return (ip, mac)
        }
        return nil
    }

    var body: some View {
        PopoverDetailPage(
            width: min(DesignSystem.Window.width, windowCoordinator.maximumContentWidth ?? DesignSystem.Window.width),
            maximumHeight: windowCoordinator.maximumDetailHeight,
            onBack: onCancel,
            onSizeChange: windowCoordinator.setContentSize
        ) {
            SheetHeader(
                title: isEditing ? L10n.string("编辑场景") : L10n.string("添加场景"),
                action: .save,
                isEnabled: isFormValid,
                onBack: onCancel,
                onAction: saveScene
            )
        } content: {
            VStack(alignment: .leading, spacing: 20) {
                // Section 1: 场景名称
                DNSFormSection(title: "场景名称") {
                    TextField("输入场景名称", text: $draft.name)
                        .kairosTextField()
                }

                // Section 2: 路由器配置
                DNSFormSection(title: "路由器配置") {
                    VStack(alignment: .leading, spacing: 12) {
                        Button("填入当前路由器") {
                            if let confirmedGateway {
                                draft.routerIP = confirmedGateway.ip
                                draft.routerMAC = confirmedGateway.mac
                            }
                        }
                        .controlSize(.small)
                        .disabled(confirmedGateway == nil)

                        // 路由器 IP
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("路由器 IP", text: $draft.routerIP)
                                .kairosTextField(isInvalid: isRouterIPInvalid)

                            if isRouterIPInvalid {
                                Text("IP 地址格式不正确")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }

                        // MAC 地址
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("MAC 地址", text: $draft.routerMAC)
                                .kairosTextField(isInvalid: isRouterMACInvalid)

                            if isRouterMACInvalid {
                                Text("MAC 地址格式不正确")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }

                // Section 3: DNS 配置
                DNSFormSection(title: "DNS 配置") {
                    VStack(alignment: .leading, spacing: 12) {
                        // 主 DNS
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("主 DNS", text: $draft.primaryDNS)
                                .kairosTextField(isInvalid: isPrimaryDNSInvalid)

                            if isPrimaryDNSInvalid {
                                Text("DNS 地址格式不正确")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }

                        // 备用 DNS
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("备用 DNS（可选）", text: $draft.secondaryDNS)
                                .kairosTextField(isInvalid: isSecondaryDNSInvalid)

                            if isSecondaryDNSInvalid {
                                Text("DNS 地址格式不正确")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, DesignSystem.Spacing.standard)
            .padding(.top, DesignSystem.Spacing.standard)
        }
    }

    // MARK: - Validation

    private var isFormValid: Bool {
        if case .success = SceneValidation.dnsControl(name: trimmedName, routerIP: trimmedRouterIP,
            routerMAC: trimmedRouterMAC, primaryDNS: trimmedPrimaryDNS, secondaryDNS: trimmedSecondaryDNS) { return true }
        return false
    }

    // MARK: - Actions

    private func saveScene() {
        // 规范化 MAC 地址（确保存储格式统一）
        guard case .success(let normalizedMAC) = SceneValidation.dnsControl(name: trimmedName,
            routerIP: trimmedRouterIP, routerMAC: trimmedRouterMAC, primaryDNS: trimmedPrimaryDNS, secondaryDNS: trimmedSecondaryDNS) else { return }

        let newScene = DNSScene(
            id: draft.editingScene?.id ?? UUID(),
            name: trimmedName,
            routerIP: trimmedRouterIP,
            routerMAC: normalizedMAC,
            primaryDNS: trimmedPrimaryDNS,
            secondaryDNS: trimmedSecondaryDNS,
            isEnabled: draft.editingScene?.isEnabled ?? DNSManager.shared.isHelperInstalled
        )
        do {
            try onSave(newScene)
            onCancel()
        } catch {
            Toast.error(error.localizedDescription)
        }
    }
}

// MARK: - Form Section Component

/// 表单分组组件（模拟 Form Section 样式）
private struct DNSFormSection<Content: View>: View {
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string(title))
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)

            content
        }
    }
}
