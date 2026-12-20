//
//  PermissionManager.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/29.
//

import Foundation
import AppKit
import ApplicationServices
import Observation

/// 权限类型
enum PermissionType {
    case accessibility      // 辅助功能权限（控制应用需要）
    case helperTool        // Helper Tool安装状态（修改DNS需要）

    var displayName: String {
        switch self {
        case .accessibility: return L10n.string("辅助功能权限")
        case .helperTool: return L10n.string("DNS Helper工具")
        }
    }

    var description: String {
        switch self {
        case .accessibility:
            return L10n.string("用于自动控制应用的启动和退出")
        case .helperTool:
            return L10n.string("用于修改系统 DNS 配置（需要系统批准）")
        }
    }

    var guideText: String {
        switch self {
        case .accessibility:
            return L10n.string("请前往：系统设置 > 隐私与安全性 > 辅助功能，添加 Kairos")
        case .helperTool:
            return L10n.string("点击「安装 Helper」，然后在系统设置的登录项与扩展中允许 Kairos")
        }
    }
}

/// 权限状态
enum PermissionStatus {
    case accessibility(granted: Bool)
    case helper(DNSManager.HelperStatus)

    var type: PermissionType {
        switch self {
        case .accessibility: .accessibility
        case .helper: .helperTool
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility(let granted): granted
        case .helper(let status): status == .healthy
        }
    }

    var statusText: String {
        switch self {
        case .accessibility: isGranted ? L10n.string("已授权") : L10n.string("未授权")
        case .helper(.unsupportedSigning): L10n.string("签名不支持")
        case .helper(.notInstalled): L10n.string("Helper 未安装")
        case .helper(.requiresApproval): L10n.string("等待系统批准")
        case .helper(.enabledUnhealthy(nil)): L10n.string("已启用，连接未验证")
        case .helper(.enabledUnhealthy): L10n.string("已启用，健康检查失败")
        case .helper(.healthy): L10n.string("连接正常")
        }
    }

    var detailText: String {
        switch self {
        case .helper(.unsupportedSigning): L10n.string("请使用带有效团队签名的 Kairos 安装 Helper")
        case .helper(.requiresApproval): L10n.string("Helper 已注册，请在系统设置的登录项中批准")
        case .helper(.enabledUnhealthy(let reason)): reason ?? L10n.string("点击「检查 Helper」重新验证连接")
        default: isGranted ? type.description : type.guideText
        }
    }

    var statusColor: NSColor { isGranted ? .systemGreen : .systemOrange }
}

/// 统一的权限管理器
@MainActor
@Observable
final class PermissionManager {
    private final class ObserverBox: @unchecked Sendable {
        nonisolated(unsafe) var observer: NSObjectProtocol?
    }

    static let shared = PermissionManager()

    private var accessibilityGranted = false
    var permissions: [PermissionStatus] {
        [.accessibility(granted: accessibilityGranted), .helper(DNSManager.shared.helperStatus)]
    }
    var allRequiredGranted: Bool { permissions.allSatisfy(\.isGranted) }

    @ObservationIgnored
    private let appDidBecomeActiveObserverBox = ObserverBox()

    private init() {
        // 初始化时在主线程检查权限
        Task { @MainActor in
            refresh()
        }

        setupActivationObserver()
    }

    /// 监听应用重新激活事件，回到前台时自动刷新权限状态
    private func setupActivationObserver() {
        appDidBecomeActiveObserverBox.observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    // MARK: - 权限刷新
    func refresh() {
        let wasAccessible = accessibilityGranted
        accessibilityGranted = checkAccessibility()
        if !wasAccessible && accessibilityGranted {
            NotificationCenter.default.post(name: .kairosAccessibilityDidGrant, object: nil)
        }
        DNSManager.shared.validateHelperIfNeeded()
    }

    // MARK: - 检查辅助功能权限
    func checkAccessibility() -> Bool {
        return AXIsProcessTrusted()
    }

    /// 请求辅助功能权限（会弹出系统提示）
    func requestAccessibility() {
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options)

        // 延迟检查（给用户时间去设置）
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            self.refresh()
        }
    }

    // MARK: - 打开系统偏好设置
    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            preconditionFailure("Invalid Accessibility settings URL")
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 获取特定权限状态
    func getPermissionStatus(_ type: PermissionType) -> PermissionStatus? {
        return permissions.first { $0.type.displayName == type.displayName }
    }

    // MARK: - 打印权限状态（调试用）
    func printStatus() {
        AppLogger.info("=== Kairos 权限状态 ===")
        for permission in permissions {
            let status = permission.isGranted ? "✅" : "❌"
            AppLogger.info("\(status) \(permission.type.displayName): \(permission.statusText)")
            if !permission.isGranted {
                AppLogger.warning("   💡 \(permission.detailText)")
            }
        }
        AppLogger.info("========================")
    }

    deinit {
        if let observer = appDidBecomeActiveObserverBox.observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

extension Notification.Name {
    static let kairosAccessibilityDidGrant = Notification.Name("Kairos.AccessibilityDidGrant")
}
