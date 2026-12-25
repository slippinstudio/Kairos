import SwiftUI

struct NetworkToolsView: View {
    @Environment(MihomoViewModel.self) private var mihomo
    @Environment(WindowCoordinator.self) private var windowCoordinator
    @Environment(NetworkToolsViewModel.self) private var maintenance
    @State private var ipQuery = IPQueryViewModel.shared
    @State private var dnsTest = DNSTestViewModel.shared
    @State private var ipQuality = IPQualityViewModel.shared
    @State private var showDeepCleanConfirmation = false

    var body: some View {
        KairosScrollView {
            VStack(alignment: .leading, spacing: 12) {
                maintenanceSection
                mihomoSection
                diagnosticsSection
            }
            .padding(14)
        }
        .onAppear {
            windowCoordinator.resetContentSize()
            mihomo.refreshStatus()
        }
        .alert("确认深度清理", isPresented: $showDeepCleanConfirmation) {
            Button("取消", role: .cancel) {}
            Button("继续清理", role: .destructive) {
                Task { await maintenance.executeDeepClean() }
            }
        } message: {
            Text("深度清理将短暂断开并恢复 Wi-Fi 连接，同时删除 Chrome 与 Firefox 的浏览器缓存，是否继续？")
        }
    }

    // MARK: - Maintenance

    private var maintenanceSection: some View {
        PanelSection("系统维护") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .foregroundStyle(.blue)
                        .frame(width: 18)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("DNS 清理")
                            .font(.callout.weight(.medium))
                        Text(maintenance.isExecuting ? L10n.string("执行中...") : L10n.string("清理网络缓存"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if maintenance.isExecuting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button("执行深度清理") {
                            showDeepCleanConfirmation = true
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.regular)
                    }
                }

                if let error = maintenance.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }

                if let lastTime = maintenance.lastExecutionTime {
                    Text("上次执行：\(lastTime, style: .date) \(lastTime, style: .time)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Mihomo

    private var mihomoSection: some View {
        PanelSection("Mihomo 内核") {
            Button {
                mihomo.refreshStatus()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.mini)
            .accessibilityLabel(Text("刷新内核状态"))
            .help("刷新内核状态")
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if let error = mihomo.configurationError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        PanelKeyValueRow(label: "关联应用", value: hostAppStatusSummary)
                        PanelKeyValueRow(
                            label: "内核状态",
                            value: mihomo.kernelStatus?.statusDescription ?? L10n.string("检测中")
                        )
                    }

                    Divider()

                    HStack(spacing: 8) {
                        kernelButton(.backup, title: "备份", icon: "tray.and.arrow.down.fill")
                        kernelButton(.restore, title: "恢复", icon: "arrow.uturn.backward.circle.fill")
                        kernelButton(.replace, title: "替换", icon: "arrow.triangle.2.circlepath")
                    }

                    if mihomo.isLoading || mihomo.isDownloading {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(mihomo.isCancelling
                                     ? L10n.string("正在取消...")
                                     : (mihomo.isDownloading ? mihomo.downloadStatusText : L10n.string("处理中")))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                if mihomo.canCancelOperation {
                                    Button("取消") {
                                        mihomo.cancelActiveOperation()
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.mini)
                                }
                            }
                            if mihomo.isDownloading, let progress = mihomo.downloadProgress {
                                ProgressView(value: progress)
                            }
                        }
                    }

                    if let lastResult = mihomo.currentOperationResult {
                        Label(lastResult.message, systemImage: lastResult.isError ? "exclamationmark.circle" : "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(lastResult.isError ? Color.orange : Color.green)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func kernelButton(_ tool: KernelTool, title: LocalizedStringKey, icon: String) -> some View {
        let isBusy = mihomo.isLoading || mihomo.isDownloading
        let enabled: Bool = {
            guard !isBusy, let config = mihomo.config, !config.kernelPath.isEmpty,
                  let status = mihomo.kernelStatus else { return false }
            switch tool {
            case .backup: return status.kernelExists && !status.backupExists
            case .restore: return status.backupExists
            case .replace: return status.kernelExists
            }
        }()

        let baseButton = Button {
            switch tool {
            case .backup: mihomo.backupKernel()
            case .restore: mihomo.restoreKernel()
            case .replace: mihomo.replaceKernel()
            }
        } label: {
            Label(title, systemImage: icon)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        .disabled(!enabled)

        return Group {
            if tool == .replace {
                baseButton.buttonStyle(.glassProminent)
            } else {
                baseButton.buttonStyle(.glass)
            }
        }
    }

    private var hostAppStatusSummary: String {
        guard let config = mihomo.config else { return "-" }
        switch mihomo.hostAppInstallStatus {
        case .notConfigured: return L10n.string("未关联")
        case .unknown: return L10n.string("检测中")
        case .notInstalled: return L10n.format("未检测到 %@", config.appDisplayName)
        case .installed:
            return L10n.format(mihomo.isHostAppRunning ? "%@ 运行中" : "%@ 未运行", config.appDisplayName)
        }
    }

    // MARK: - Diagnostics (Open Standalone Windows)

    private var diagnosticsSection: some View {
        PanelSection("网络检测") {
            VStack(spacing: 0) {
                diagnosticRow(
                    title: "IP 查询",
                    status: L10n.string(ipQuery.isLoading ? "查询中..." : ipQuery.result != nil ? "查看结果" : "查询 IP 信息"),
                    icon: "network",
                    color: .purple
                ) {
                    windowCoordinator.hideMainWindow()
                    StandaloneWindowManager.shared.openNetworkTool(.ipQuery)
                }

                Divider()

                diagnosticRow(
                    title: "DNS 测试",
                    status: L10n.string(dnsTest.state == .testing ? "测试中..." : dnsTest.state == .result ? "查看结果" : "测试解析速度"),
                    icon: "network.badge.shield.half.filled",
                    color: .green
                ) {
                    windowCoordinator.hideMainWindow()
                    StandaloneWindowManager.shared.openNetworkTool(.dnsTest)
                }

                Divider()

                diagnosticRow(
                    title: "IP 质量",
                    status: L10n.string(ipQuality.isLoading ? "检测中" : ipQuality.result != nil ? "查看结果" : "检测当前网络"),
                    icon: "shield.checkered",
                    color: .orange
                ) {
                    windowCoordinator.hideMainWindow()
                    StandaloneWindowManager.shared.openNetworkTool(.ipQuality)
                }
            }
        }
    }

    private func diagnosticRow(
        title: LocalizedStringKey,
        status: String,
        icon: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct IPQueryResultContent: View {
    let result: IPQueryResult

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                InfoRow(label: "自治系统号", value: result.asn).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "IP类型", value: result.ipType).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "组织", value: result.organization).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "时区", value: result.timezone).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "使用地", value: result.location.usageLocation).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "注册地", value: result.registrationCountry).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "城市", value: result.location.cityDisplay).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "坐标", value: result.coordinates?.displayString ?? "—").padding(.vertical, 8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            }

            if let coordinates = result.coordinates {
                MapView(latitude: coordinates.latitude, longitude: coordinates.longitude)
                    .frame(minHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                    }
            }
        }
    }

    private var rowDivider: some View {
        Divider().overlay(Color.primary.opacity(0.05))
    }
}

// MARK: - ViewModel

/// 网络工具 ViewModel
@MainActor
@Observable
final class NetworkToolsViewModel {
    var isExecuting = false
    var errorMessage: String?
    var lastExecutionTime: Date?

    private let service = NetworkMaintenanceService()

    var hasPendingWiFiRecovery: Bool {
        service.hasPendingWiFiRecovery
    }

    func waitForWiFiRecoveryBeforeTermination(timeout: Duration = .seconds(10)) async {
        await service.waitForWiFiRecoveryBeforeTermination(timeout: timeout)
    }

    func executeDeepClean() async {
        guard !isExecuting else { return }
        isExecuting = true
        errorMessage = nil
        defer { isExecuting = false }

        do {
            try await service.deepClean()
            lastExecutionTime = Date()
            Toast.success(L10n.string("深度清理完成"))
            AppLogger.info("✅ 深度清理成功")
        } catch {
            errorMessage = error.localizedDescription
            Toast.error(error.localizedDescription)
            AppLogger.error("深度清理失败", error: error)
        }
    }
}
