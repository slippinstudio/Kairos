//
//  EmailTestUseCase.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/31.
//  Refactored from IPQualityViewModel.swift - Email service testing logic
//
//  ⚠️ 2026/01/06 重构：修复 withCheckedContinuation 死锁问题
//  - 原问题：NWConnection 进入 .waiting 状态时，continuation 永不 resume
//  - 根因：checkAndSet() 在 default 分支被调用但不 resume，污染了超时机制
//  - 修复：重新设计状态机，确保所有路径都能正确 resume
//

import Foundation
import Network

/// 邮件服务测试用例 - 负责测试邮件端口和SMTP连接
///
/// ## 架构说明
/// - 使用 `NWConnection` 原生 API 测试 TCP 端口连通性
/// - 内置超时机制，防止网络阻塞导致任务卡死
/// - 线程安全的 continuation resume 保护
///
/// ## 2026/01/06 重构
/// - 修复了 `.waiting` 状态导致的死锁问题
/// - 重新设计了状态锁逻辑，确保 continuation 必定被 resume
@MainActor
final class EmailTestUseCase {

    private final class SMTPProbeState: @unchecked Sendable {
        private let lock = NSLock()
        private var didStartBannerRead = false
        private var port25Connected = false

        var isPort25Open: Bool {
            lock.withLock { port25Connected }
        }

        func markPort25Ready() -> Bool {
            lock.withLock {
                port25Connected = true
                guard !didStartBannerRead else { return false }
                didStartBannerRead = true
                return true
            }
        }
    }

    /// 测试超时时间（秒）
    private let connectionTimeout: TimeInterval = 5.0

    // MARK: - Public API

    /// 测试邮件服务可用性
    /// - Parameter ip: 当前 IP 地址（保留参数，未来可能用于特定测试）
    /// - Returns: 邮件服务状态
    func testEmailServices(ip: String) async -> EmailStatus {
        AppLogger.debug("📧 开始邮件服务测试")

        let status = await testSMTPConnection(
            host: "gmail-smtp-in.l.google.com",
            port: 25,
            label: "SMTP"
        )

        AppLogger.debug("📧 邮件服务测试完成: Port25=\(status.port25Open), SMTP=\(status.smtpConnectable)")

        return status
    }

    // MARK: - Private Implementation

    /// 测试 TCP 连接并读取 SMTP 220 欢迎横幅（带超时保护）
    private func testSMTPConnection(host: String, port: UInt16, label: String) async -> EmailStatus {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            AppLogger.error("[\(label)] 无效的端口号: \(port)")
            return EmailStatus(smtpConnectable: false, port25Open: false)
        }

        let probeState = SMTPProbeState()

        // 使用 TaskGroup 实现超时控制；若已建立 TCP 连接再超时，保留 port25Open 状态
        return await withTaskGroup(of: EmailStatus.self) { group in
            group.addTask {
                await self.performConnectionTest(host: host, port: nwPort, label: label, probeState: probeState)
            }

            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(self.connectionTimeout * 1_000_000_000))
                return EmailStatus(smtpConnectable: false, port25Open: probeState.isPort25Open)
            }

            guard let result = await group.next() else {
                return EmailStatus(smtpConnectable: false, port25Open: probeState.isPort25Open)
            }

            group.cancelAll()
            return result
        }
    }

    /// 执行实际的连接测试与 SMTP 220 握手验证
    nonisolated private func performConnectionTest(
        host: String,
        port: NWEndpoint.Port,
        label: String,
        probeState: SMTPProbeState
    ) async -> EmailStatus {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let operation = NetworkProbeOperation<EmailStatus>()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                connection.stateUpdateHandler = { [weak connection] state in
                    switch state {
                    case .ready:
                        guard probeState.markPort25Ready(), let connection else { return }
                        AppLogger.debug("[\(label)] TCP 已连接，等待 SMTP 220 横幅")
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, _, error in
                            if let error {
                                AppLogger.debug("[\(label)] SMTP 横幅读取失败: \(error.localizedDescription)")
                                operation.finish(EmailStatus(smtpConnectable: false, port25Open: true))
                                return
                            }
                            let banner = data.flatMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .ascii) }?
                                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            let isSMTPReady = banner.hasPrefix("220")
                            AppLogger.debug("[\(label)] SMTP 响应: \(banner.prefix(64))")
                            operation.finish(EmailStatus(smtpConnectable: isSMTPReady, port25Open: true))
                        }
                    case .failed(let error):
                        AppLogger.debug("[\(label)] 连接失败: \(error.localizedDescription)")
                        operation.finish(EmailStatus(smtpConnectable: false, port25Open: probeState.isPort25Open))
                    case .waiting(let error):
                        AppLogger.debug("[\(label)] 等待中: \(error.localizedDescription)")
                    case .cancelled:
                        operation.finish(EmailStatus(smtpConnectable: false, port25Open: probeState.isPort25Open))
                    case .setup, .preparing:
                        break
                    @unknown default:
                        AppLogger.warning("[\(label)] 未知连接状态")
                        operation.finish(EmailStatus(smtpConnectable: false, port25Open: probeState.isPort25Open))
                    }
                }
                operation.start(connection, continuation: continuation)
            }
        } onCancel: {
            operation.finish(EmailStatus(smtpConnectable: false, port25Open: probeState.isPort25Open))
        }
    }
}
