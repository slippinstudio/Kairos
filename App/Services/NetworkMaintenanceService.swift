//
//  NetworkMaintenanceService.swift
//  Kairos
//
//  Created by SlippinDylan on 2026/01/04.
//

import Foundation
import CoreWLAN
import SystemConfiguration
import os

/// 网络维护服务
///
/// ## 职责
/// - 提供系统级网络维护工具（DNS缓存清理、网络接口重置等）
/// - 优先使用 Swift 原生 API，最小化外部命令依赖
/// - 将需要 root 权限的固定命令交给 SMAppService LaunchDaemon
///
/// ## 设计说明
/// - **最小 shell 原则**: 只在无原生 API 时使用 shell
/// - **原生 API 优先**:
///   - WiFi 控制 → CoreWLAN.framework
///   - 文件操作 → FileManager
///   - 网络接口刷新 → Helper 中的 SystemConfiguration.framework
/// - **必要的 shell**:
///   - DNS 缓存清理（无公开 API）
///   - ARP 清理（sysctl 过于复杂）
///   - purge（无公开 API）
///
/// ## 架构优势
/// - 类型安全，编译时检查
/// - 错误处理精细
/// - 无进程 fork 开销
/// - 符合 Apple 开发规范
final class NetworkMaintenanceService {

    // MARK: - Error Types

    enum MaintenanceError: LocalizedError {
        case wifiInterfaceNotFound
        case wifiControlFailed(String)
        case wifiRecoveryFailed(operation: String, recovery: String)
        case helperUnavailable

        var errorDescription: String? {
            switch self {
            case .wifiInterfaceNotFound:
                return L10n.string("未找到 WiFi 网卡")
            case .wifiControlFailed(let message):
                return L10n.format("WiFi 控制失败: %@", message)
            case .wifiRecoveryFailed(let operation, let recovery):
                return L10n.format("网络维护失败且 WiFi 恢复失败。维护错误: %@；恢复错误: %@", operation, recovery)
            case .helperUnavailable:
                return L10n.string("DNS Helper 未启用，请先在设置中注册并批准 Helper")
            }
        }
    }

    private let wifiRecoveryGuard = WiFiRecoveryGuard()

    nonisolated var hasPendingWiFiRecovery: Bool {
        wifiRecoveryGuard.isPending
    }

    nonisolated func waitForWiFiRecoveryBeforeTermination(timeout: Duration = .seconds(10)) async {
        await wifiRecoveryGuard.waitUntilRestored(timeout: timeout)
    }

    // MARK: - Initialization

    nonisolated init() {
        // 无状态服务，无需初始化
    }

    // MARK: - Public Methods - Deep Clean

    /// 深度清理
    ///
    /// ## 实现说明（方案 C）
    /// 1. ✅ [Swift] 记录 WiFi 状态，并在开启时暂时关闭
    /// 2. ⚠️ [Helper] 刷新 DNS 缓存（无公开 API）
    /// 3. ⚠️ [Helper] 清除 ARP 缓存
    /// 4. ✅ [Swift] 等待网络维护完成
    /// 5. ✅ [Swift] 恢复 WiFi 原始状态
    /// 6. ✅ [Helper] SystemConfiguration 请求 DHCP 立即刷新
    /// 7. ✅ [Swift] FileManager 清理浏览器缓存
    /// 8. ⚠️ [Helper] 刷新 DNS 并清理非活跃内存
    ///
    /// - Throws: MaintenanceError
    nonisolated func deepClean() async throws {
        AppLogger.info("⚠️ 开始深度清理")

        let helperAvailable = await MainActor.run {
            DNSManager.shared.checkHelperStatus()
            return DNSManager.shared.isHelperInstalled
        }
        guard helperAvailable else {
            throw MaintenanceError.helperUnavailable
        }

        let wifiState = try await prepareWiFiForMaintenance()
        var wifiRestorePending = wifiState.wasPoweredOn

        do {
            AppLogger.debug("步骤 2/8: 通过 Helper 清理 DNS 缓存")
            try await DNSManager.shared.flushDNSCacheForMaintenance()

            AppLogger.debug("步骤 3/8: 通过 Helper 清除 ARP 缓存")
            try await DNSManager.shared.clearARPCache()

            AppLogger.debug("步骤 4/8: 等待 2 秒")
            try await Task.sleep(nanoseconds: 2_000_000_000)
        } catch {
            let operationError = error
            do {
                try await restoreWiFiIfNeeded(wifiState)
                wifiRestorePending = false
            } catch {
                wifiRestorePending = false
                throw MaintenanceError.wifiRecoveryFailed(
                    operation: operationError.localizedDescription,
                    recovery: error.localizedDescription
                )
            }
            throw operationError
        }

        if wifiRestorePending {
            AppLogger.debug("步骤 5/8: 恢复 WiFi 原始状态（CoreWLAN）")
            try await restoreWiFiIfNeeded(wifiState)
        }

        if let interfaceName = wifiState.interfaceName, wifiState.wasPoweredOn {
            await waitForWiFiReadiness(interfaceName: interfaceName)
            AppLogger.debug("步骤 6/8: 通过 Helper 刷新网络接口")
            do {
                try await DNSManager.shared.refreshNetworkInterface(interfaceName)
            } catch {
                // Interface association may still be settling; continue cleaning browser and memory caches.
                AppLogger.warning("网络接口刷新失败，继续执行后续清理: \(error.localizedDescription)")
            }
        } else {
            AppLogger.debug("步骤 6/8: 未启用或无 WiFi 接口，跳过网络接口刷新")
        }

        // 7. ✅ [Swift] 清理浏览器缓存（FileManager）
        AppLogger.debug("步骤 7/8: 清理浏览器缓存（FileManager）")
        await clearBrowserCaches()

        // 8. ⚠️ [Shell] 再次刷新 DNS + 清理系统缓存（无原生 API）
        AppLogger.debug("步骤 8/8: 通过 Helper 执行最终清理")
        try await DNSManager.shared.flushDNSCacheForMaintenance()
        try await DNSManager.shared.purgeInactiveMemory()

        AppLogger.info("✅ 深度清理完成")
    }

    // MARK: - Private Methods - WiFi Control (CoreWLAN)

    /// 关闭 WiFi（使用 CoreWLAN.framework）
    ///
    /// ## 实现说明
    /// - 使用 CWWiFiClient 获取 WiFi 接口
    /// - 调用 setPower(false) 关闭
    ///
    /// - Throws: MaintenanceError.wifiInterfaceNotFound, MaintenanceError.wifiControlFailed
    private struct WiFiState: Sendable {
        let interfaceName: String?
        let wasPoweredOn: Bool
    }

    private nonisolated func prepareWiFiForMaintenance() async throws -> WiFiState {
        let guardBox = wifiRecoveryGuard
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let client = CWWiFiClient.shared()

                guard let interface = client.interface(),
                      let interfaceName = interface.interfaceName else {
                    AppLogger.info("未检测到 Wi-Fi 接口，跳过 Wi-Fi 重置步骤")
                    continuation.resume(
                        returning: WiFiState(interfaceName: nil, wasPoweredOn: false)
                    )
                    return
                }

                let wasPoweredOn = interface.powerOn()
                guard wasPoweredOn else {
                    AppLogger.debug("WiFi 原本已关闭: \(interfaceName)")
                    continuation.resume(
                        returning: WiFiState(interfaceName: interfaceName, wasPoweredOn: false)
                    )
                    return
                }

                do {
                    try interface.setPower(false)
                    guardBox.beginPendingRestore()
                    AppLogger.debug("WiFi 已关闭: \(interfaceName)")
                    continuation.resume(
                        returning: WiFiState(interfaceName: interfaceName, wasPoweredOn: true)
                    )
                } catch {
                    continuation.resume(throwing: MaintenanceError.wifiControlFailed(error.localizedDescription))
                }
            }
        }
    }

    /// 开启 WiFi（使用 CoreWLAN.framework）
    ///
    /// - Throws: MaintenanceError.wifiInterfaceNotFound, MaintenanceError.wifiControlFailed
    private nonisolated func restoreWiFiIfNeeded(_ state: WiFiState) async throws {
        guard state.wasPoweredOn, let interfaceName = state.interfaceName else { return }

        let guardBox = wifiRecoveryGuard
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                defer { guardBox.endPendingRestore() }
                let client = CWWiFiClient.shared()

                guard let interface = client.interface(withName: interfaceName) else {
                    continuation.resume(throwing: MaintenanceError.wifiInterfaceNotFound)
                    return
                }

                do {
                    try interface.setPower(true)
                    AppLogger.debug("WiFi 已恢复: \(interfaceName)")
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: MaintenanceError.wifiControlFailed(error.localizedDescription))
                }
            }
        }
    }

    private nonisolated func waitForWiFiReadiness(interfaceName: String) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            if isInterfaceReadyForRefresh(interfaceName) {
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private nonisolated func isInterfaceReadyForRefresh(_ interfaceName: String) -> Bool {
        guard let interface = CWWiFiClient.shared().interface(withName: interfaceName),
              interface.powerOn() else {
            return false
        }
        guard let store = SCDynamicStoreCreate(nil, "Kairos.Maintenance" as CFString, nil, nil),
              let dict = SCDynamicStoreCopyValue(
                  store,
                  "State:/Network/Interface/\(interfaceName)/IPv4" as CFString
              ) as? [String: Any],
              let addresses = dict["Addresses"] as? [String] else {
            return false
        }
        return !addresses.isEmpty
    }

    // MARK: - Private Methods - Browser Cache (FileManager)

    /// 清理浏览器缓存（使用 FileManager）
    ///
    /// ## 实现说明
    /// - Chrome 缓存路径: ~/Library/Caches/Google/Chrome/Default/Cache
    /// - Firefox 缓存路径: ~/Library/Caches/Firefox/Profiles/*/cache2
    ///
    /// ## 优势
    /// - 完全原生，无需 shell
    /// - 精细的错误处理
    /// - 线程安全
    private nonisolated func clearBrowserCaches() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                let fileManager = FileManager.default

                // 清理 Chrome 缓存
                let chromeCachePath = fileManager.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache")
                if fileManager.fileExists(atPath: chromeCachePath.path) {
                    do {
                        try fileManager.removeItem(at: chromeCachePath)
                        AppLogger.debug("✅ Chrome 缓存已清理")
                    } catch {
                        AppLogger.warning("Chrome 缓存清理失败: \(error.localizedDescription)")
                    }
                }

                // 清理 Firefox 缓存
                let firefoxCachePath = fileManager.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Caches/Firefox/Profiles")
                if fileManager.fileExists(atPath: firefoxCachePath.path) {
                    if let enumerator = fileManager.enumerator(at: firefoxCachePath, includingPropertiesForKeys: nil) {
                        for case let fileURL as URL in enumerator {
                            if fileURL.lastPathComponent == "cache2" {
                                enumerator.skipDescendants()
                                do {
                                    try fileManager.removeItem(at: fileURL)
                                    AppLogger.debug("✅ Firefox 缓存已清理: \(fileURL.path)")
                                } catch {
                                    AppLogger.warning("Firefox 缓存清理失败: \(error.localizedDescription)")
                                }
                            }
                        }
                    }
                }

                continuation.resume()
            }
        }
    }

}

private nonisolated final class WiFiRecoveryGuard: Sendable {
    private struct State {
        var pendingRestoreCount = 0
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        var timedOutWaiters: Set<UUID> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isPending: Bool {
        state.withLock { $0.pendingRestoreCount > 0 }
    }

    func beginPendingRestore() {
        state.withLock { $0.pendingRestoreCount += 1 }
    }

    func endPendingRestore() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.pendingRestoreCount = max(0, state.pendingRestoreCount - 1)
            guard state.pendingRestoreCount == 0 else { return [] }
            let pending = Array(state.waiters.values)
            state.waiters.removeAll()
            return pending
        }
        waiters.forEach { $0.resume() }
    }

    func waitUntilRestored(timeout: Duration) async {
        guard isPending else { return }
        let id = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finishWaiter(id: id)
        }
        await withCheckedContinuation { continuation in
            let resumeImmediately = state.withLock { state -> Bool in
                if state.timedOutWaiters.remove(id) != nil {
                    return true
                }
                guard state.pendingRestoreCount > 0 else { return true }
                state.waiters[id] = continuation
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
        timeoutTask.cancel()
        state.withLock { _ = $0.timedOutWaiters.remove(id) }
    }

    private func finishWaiter(id: UUID) {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if let existing = state.waiters.removeValue(forKey: id) {
                return existing
            }
            state.timedOutWaiters.insert(id)
            return nil
        }
        continuation?.resume()
    }
}
