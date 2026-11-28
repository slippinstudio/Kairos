//
//  AboutView.swift
//  Kairos
//
//  Created by SlippinDylan on 2026/03/09.
//  关于页面 - 适配 Cleanroom 设计风格
//

import SwiftUI

struct AboutView: View {
    private let updater = ApplicationUpdateController.shared

    /// 从 Bundle 中获取应用版本号
    private var appVersion: String {
        guard let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String else {
            preconditionFailure("The app bundle must contain version metadata")
        }
        return "\(version) (\(build))"
    }

    var body: some View {
        GeometryReader { geometry in
            KairosScrollView {
                content.frame(minHeight: geometry.size.height)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: DesignSystem.Spacing.extraLarge) {
                // 应用图标
                if let appIcon = NSApplication.shared.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 128, height: 128)
                        .clipShape(RoundedRectangle(cornerRadius: DesignSystem.CornerRadius.large))
                        .shadow(color: .black.opacity(0.1), radius: 10, x: 0, y: 4)
                } else {
                    // 兜底图标
                    ZStack {
                        RoundedRectangle(cornerRadius: DesignSystem.CornerRadius.large)
                            .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 128, height: 128)
                        
                        Image(systemName: "wifi.router.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: .black.opacity(0.1), radius: 10, x: 0, y: 4)
                }

                VStack(spacing: DesignSystem.Spacing.small) {
                    Text("Kairos")
                        .font(.system(size: 32, weight: .bold))
                        .tracking(1.0)

                    Text("版本 \(appVersion)")
                        .font(.system(size: DesignSystem.FontSize.body))
                        .foregroundStyle(.secondary)

                    Button("检查更新") {
                        updater.checkForUpdates()
                    }
                    .disabled(!updater.canCheckForUpdates)
                }

                VStack(spacing: DesignSystem.Spacing.medium) {
                    Text("极简、高效、智能的网络自动化工具")
                        .font(.system(size: DesignSystem.FontSize.body))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, DesignSystem.Spacing.large)

                    Divider()
                        .frame(width: 200)
                        .padding(.vertical, DesignSystem.Spacing.small)

                    VStack(spacing: DesignSystem.Spacing.extraSmall) {
                        Text("Copyright © 2025-2026 SlippinDylan Studio")
                            .font(.system(size: DesignSystem.FontSize.caption))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.bottom, DesignSystem.Spacing.extraLarge * 2)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    AboutView()
}
