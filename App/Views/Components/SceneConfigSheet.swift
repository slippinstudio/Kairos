//
//  SceneConfigSheet.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/25.
//

import SwiftUI

struct SceneConfigSheet: View {
    @Environment(NetworkMonitor.self) private var networkMonitor
    @Binding var draft: AppSceneEditorDraft

    let onCancel: () -> Void
    let onSave: (NetworkScene) throws -> Void

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRouterIP: String {
        draft.routerIP.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRouterMAC: String {
        draft.routerMAC.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isRouterIPInvalid: Bool {
        !trimmedRouterIP.isEmpty && !NetworkValidator.isValidIPv4(trimmedRouterIP)
    }

    private var isRouterMACInvalid: Bool {
        !trimmedRouterMAC.isEmpty && !NetworkValidator.isValidMAC(trimmedRouterMAC)
    }

    private var confirmedGateway: (ip: String, mac: String)? {
        if case let .confirmed(ip, mac) = networkMonitor.gatewayIdentity {
            return (ip, mac)
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            KairosScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    FormSection(title: "场景名称") {
                        TextField("输入场景名称", text: $draft.name)
                            .kairosTextField()
                    }

                    FormSection(title: "路由器配置") {
                        VStack(alignment: .leading, spacing: 10) {
                            Button("填入当前路由器") {
                                if let confirmedGateway {
                                    draft.routerIP = confirmedGateway.ip
                                    draft.routerMAC = confirmedGateway.mac
                                }
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .disabled(confirmedGateway == nil)

                            VStack(alignment: .leading, spacing: 4) {
                                TextField("路由器 IP", text: $draft.routerIP)
                                    .kairosTextField(isInvalid: isRouterIPInvalid)

                                if isRouterIPInvalid {
                                    Text("IP 地址格式不正确")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                            }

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

                    FormSection(title: "控制应用") {
                        VStack(alignment: .leading, spacing: 8) {
                            if draft.controlApps.isEmpty {
                                Text("暂未添加应用")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 12)
                            } else {
                                ForEach(draft.controlApps, id: \.self) { app in
                                    HStack {
                                        Image(nsImage: AppControlPresentation.icon(for: app))
                                            .resizable()
                                            .frame(width: 24, height: 24)

                                        Text(AppControlPresentation.name(for: app))
                                            .font(.callout)

                                        Spacer()

                                        Button {
                                            draft.controlApps.removeAll { $0 == app }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                                .font(.system(size: 16))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 10)
                                    .background(Color(nsColor: .quaternarySystemFill))
                                    .clipShape(RoundedRectangle(cornerRadius: DesignSystem.CornerRadius.small))
                                    .help(app)
                                }
                            }

                            Button("添加应用") {
                                Task {
                                    await selectApplication()
                                }
                            }
                            .buttonStyle(.glass)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Button("取消", role: .cancel, action: onCancel)
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存", action: saveScene)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isFormValid)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private var isFormValid: Bool {
        if case .success = SceneValidation.appControl(
            name: trimmedName,
            routerIP: trimmedRouterIP,
            routerMAC: trimmedRouterMAC,
            apps: draft.controlApps
        ) { return true }
        return false
    }

    private func selectApplication() async {
        let urls = await FilePanelHelper.selectApplications(
            allowMultiple: true,
            message: "选择要控制的应用"
        )

        for url in urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier,
               let selfID = Bundle.main.bundleIdentifier,
               !selfID.isEmpty,
               bundleID == selfID {
                Toast.error(L10n.string("不能控制 Kairos 自身"))
                continue
            }
            if !draft.controlApps.contains(url.path) {
                draft.controlApps.append(url.path)
            }
        }
    }

    private func saveScene() {
        guard case .success(let normalizedMAC) = SceneValidation.appControl(
            name: trimmedName,
            routerIP: trimmedRouterIP,
            routerMAC: trimmedRouterMAC,
            apps: draft.controlApps
        ) else { return }

        let newScene = NetworkScene(
            id: draft.editingScene?.id ?? UUID(),
            name: trimmedName,
            routerIP: trimmedRouterIP,
            routerMAC: normalizedMAC,
            controlApps: draft.controlApps,
            isEnabled: draft.editingScene?.isEnabled ?? false
        )
        do {
            try onSave(newScene)
            onCancel()
        } catch {
            Toast.error(error.localizedDescription)
        }
    }
}

private struct FormSection<Content: View>: View {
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
