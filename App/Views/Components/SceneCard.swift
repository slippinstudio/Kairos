//
//  SceneCard.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/25.
//

import SwiftUI

struct SceneCard: View {
    @Binding var scene: NetworkScene
    let isMatched: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void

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

                Toggle("应用控制", isOn: $scene.isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.mini)
                    .help("应用控制")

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
            }

            if !scene.controlApps.isEmpty {
                Divider()
                HStack(spacing: 6) {
                    ForEach(scene.controlApps.prefix(6), id: \.self) { app in
                        Image(nsImage: AppControlPresentation.icon(for: app))
                            .resizable()
                            .frame(width: 18, height: 18)
                            .help(AppControlPresentation.name(for: app))
                    }
                    if scene.controlApps.count > 6 {
                        Text("+\(scene.controlApps.count - 6)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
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
}
