//
//  DNSSceneCard.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/25.
//

import SwiftUI

struct DNSSceneCard: View {
    @Binding var scene: DNSScene
    let isMatched: Bool
    var isShadowed: Bool = false
    var applicationStatus: NetworkMonitor.DNSApplicationStatus = .idle
    let onEdit: () -> Void
    let onDelete: () -> Void
    var onRetry: (() -> Void)? = nil
    var onHelperNotInstalled: (() -> Void)? = nil

    @State private var dnsManager = DNSManager.shared
    @State private var showDeleteConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isMatched ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                    .accessibilityLabel(isMatched ? Text("已匹配") : Text("未匹配"))
                    .help(isMatched ? Text("已匹配") : Text("未匹配"))

                Text(scene.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Toggle("DNS 控制", isOn: Binding(
                    get: { scene.isEnabled },
                    set: { newValue in
                        if newValue && !dnsManager.isHelperInstalled {
                            onHelperNotInstalled?()
                        } else {
                            scene.isEnabled = newValue
                        }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.mini)
                .help("DNS 控制")

                Button(action: onEdit) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.mini)
                .accessibilityLabel(Text("编辑"))
                .help("编辑")

                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.red)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.mini)
                .accessibilityLabel(Text("删除"))
                .help("删除")
            }

            if isShadowed {
                Label("已被同网关优先场景覆盖，当前不会生效", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if isMatched {
                dnsApplicationStatusView
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("网关 IP")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(scene.routerIP)
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(scene.routerIP)
                }
                GridRow {
                    Text("网关 MAC")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(scene.routerMAC)
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(scene.routerMAC)
                }
                GridRow {
                    Text("目标 DNS")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(dnsSummary)
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(dnsSummary)
                }
            }
        }
        .padding(10)
        .background(
            Color.primary.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .alert("删除场景", isPresented: $showDeleteConfirmation) {
            Button("删除", role: .destructive, action: onDelete)
            Button("取消", role: .cancel) { }
        } message: {
            Text(L10n.format("确定要删除场景「%@」吗？", scene.name))
        }
    }

    private var dnsSummary: String {
        scene.secondaryDNS.isEmpty ? scene.primaryDNS : "\(scene.primaryDNS)\n\(scene.secondaryDNS)"
    }

    @ViewBuilder
    private var dnsApplicationStatusView: some View {
        switch applicationStatus {
        case .idle:
            EmptyView()
        case .applying:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("正在应用 DNS...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .applied:
            Label("已应用当前 DNS", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                if let onRetry {
                    Button("重试", action: onRetry)
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
            }
        }
    }
}
