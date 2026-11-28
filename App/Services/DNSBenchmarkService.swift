//
//  DNSBenchmarkService.swift
//  Kairos
//
//  Created by SlippinDylan on 2026/01/04.
//

import Foundation
import Network
import os

/// DNS 性能测试服务
///
/// ## 职责
/// - 使用 UDP DNS 查询测试指定 DNS 服务器的解析速度
/// - 复刻 `test_dns.sh` 的测试逻辑（10轮测试，0.5秒间隔）
/// - 提供进度流式更新，支持 UI 实时刷新
///
/// ## 设计说明
/// - **无状态服务**: 所有方法都是纯函数，无副作用
/// - **并发安全**: 使用 `nonisolated` 方法，允许后台执行
/// - **错误处理**: 完整的超时保护和异常捕获
/// - **结构化结果**: 返回 `DNSTestResult` 结构体，避免异常
///
/// ## 使用方式
/// ```swift
/// let service = DNSBenchmarkService()
/// for await event in service.testDNS(server: "223.5.5.5", domains: sites) {
///     // Handle progress updates and the completed results for this run.
/// }
/// ```
actor DNSBenchmarkService {
    // MARK: - Constants

    /// 每个域名的测试轮数（复刻 bash 脚本的 ROUNDS=10）
    nonisolated private static let testRounds = 10

    /// 每轮测试的间隔时间（秒）（复刻 bash 脚本的 sleep 0.5）
    nonisolated private static let intervalSeconds: TimeInterval = 0.5

    /// 单次 DNS 查询超时时间（秒）
    nonisolated private static let queryTimeout: TimeInterval = 3.0

    enum Event: Sendable {
        case progress(DNSTestProgress)
        case completed([DNSTestResult])
    }

    // Each stream owns its producer and results; cancelling one run cannot affect another.
    nonisolated func testDNS(server: String, domains: [String]) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let producer = Task {
                defer { continuation.finish() }
                var results: [DNSTestResult] = []

                for (index, domain) in domains.enumerated() {
                    var totalTime = 0
                    var maxTime = 0
                    var minTime = Int.max
                    var successCount = 0

                    for round in 1...Self.testRounds {
                        guard !Task.isCancelled else { return }
                        continuation.yield(.progress(DNSTestProgress(
                            currentDomain: domain,
                            currentRound: round,
                            completedDomains: index,
                            totalDomains: domains.count
                        )))

                        let queryTime = await Self.executeDNSQuery(server: server, domain: domain)
                        guard !Task.isCancelled else { return }
                        if let queryTime {
                            totalTime += queryTime
                            maxTime = max(maxTime, queryTime)
                            minTime = min(minTime, queryTime)
                            successCount += 1
                            AppLogger.debug("[\(domain)] Round \(round): \(queryTime) ms")
                        } else {
                            AppLogger.warning("[\(domain)] Round \(round): Failed")
                        }

                        if round < Self.testRounds {
                            do {
                                try await Task.sleep(nanoseconds: UInt64(Self.intervalSeconds * 1_000_000_000))
                            } catch {
                                return
                            }
                        }
                    }

                    results.append(DNSTestResult(
                        domain: domain,
                        averageTime: successCount > 0 ? Double(totalTime) / Double(successCount) : 0,
                        maxTime: maxTime,
                        minTime: minTime == Int.max ? 0 : minTime,
                        successCount: successCount,
                        totalCount: Self.testRounds
                    ))
                }

                guard !Task.isCancelled else { return }
                continuation.yield(.completed(results))
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    // MARK: - Private Methods - DNS Query Execution

    /// 执行 DNS 查询并测量时间
    ///
    /// ## 实现说明
    /// - 使用 `NWConnection(host:port:using:.udp)` 直接向指定 DNS 服务器发送查询报文
    /// - 手动构造最小 DNS A Record 查询报文
    /// - 收到合法响应后，以响应往返时间作为延迟指标
    ///
    /// ## 错误处理
    /// - 解析失败 → 返回 nil
    /// - 超时保护 → 3 秒内未收到合法响应则返回 nil
    ///
    /// - Parameters:
    ///   - server: DNS 服务器地址（IPv4/IPv6 字符串）
    ///   - domain: 域名
    /// - Returns: 查询时间（毫秒），失败时返回 nil
    nonisolated private static func executeDNSQuery(server: String, domain: String) async -> Int? {
        await withTaskGroup(of: Int?.self) { group in
            group.addTask {
                await Self.performUDPDNSQuery(server: server, domain: domain)
            }

            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.queryTimeout * 1_000_000_000))
                return nil
            }

            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    /// 向指定 DNS 服务器发送单次 UDP 查询
    nonisolated private static func performUDPDNSQuery(server: String, domain: String) async -> Int? {
        let transactionID = UInt16.random(in: UInt16.min...UInt16.max)

        guard let query = buildDNSQuery(domain: domain, transactionID: transactionID) else {
            AppLogger.warning("DNS 查询报文构造失败: \(domain)")
            return nil
        }

        let connection = NWConnection(
            host: NWEndpoint.Host(server),
            port: 53,
            using: .udp
        )

        let operation = NetworkProbeOperation<Int?>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                connection.stateUpdateHandler = { [weak connection] state in
                    guard let connection else { return }
                    switch state {
                    case .ready:
                        let startTime = ContinuousClock.now

                        connection.send(content: query, completion: .contentProcessed { error in
                            if let error {
                                AppLogger.warning("DNS 查询发送失败: \(domain), 错误: \(error.localizedDescription)")
                                operation.finish(nil)
                                return
                            }

                            connection.receiveMessage { data, _, _, error in
                                guard error == nil, let data else {
                                    if let error {
                                        AppLogger.warning("DNS 查询接收失败: \(domain), 错误: \(error.localizedDescription)")
                                    }
                                    operation.finish(nil)
                                    return
                                }

                                let duration = startTime.duration(to: .now)
                                let elapsed = max(
                                    0,
                                    Int(duration.components.seconds * 1000) +
                                        Int(duration.components.attoseconds / 1_000_000_000_000_000)
                                )
                                let isValid = Self.validateDNSResponse(
                                    data,
                                    transactionID: transactionID
                                )

                                operation.finish(isValid ? elapsed : nil)
                            }
                        })

                    case .failed(let error):
                        AppLogger.warning("DNS 连接失败: \(domain), 错误: \(error.localizedDescription)")
                        operation.finish(nil)

                    case .cancelled:
                        operation.finish(nil)

                    case .setup, .preparing, .waiting:
                        break

                    @unknown default:
                        operation.finish(nil)
                    }
                }

                operation.start(connection, continuation: continuation)
            }
        } onCancel: {
            operation.finish(nil)
        }
    }

    /// 构造最小 DNS A Record 查询报文
    nonisolated private static func buildDNSQuery(domain: String, transactionID: UInt16) -> Data? {
        guard let qname = Self.encodeDomainName(domain) else {
            return nil
        }

        var data = Data()
        Self.appendUInt16(transactionID, to: &data)   // ID
        Self.appendUInt16(0x0100, to: &data)          // 标准递归查询
        Self.appendUInt16(1, to: &data)               // QDCOUNT
        Self.appendUInt16(0, to: &data)               // ANCOUNT
        Self.appendUInt16(0, to: &data)               // NSCOUNT
        Self.appendUInt16(0, to: &data)               // ARCOUNT
        data.append(qname)                       // QNAME
        Self.appendUInt16(1, to: &data)               // QTYPE = A
        Self.appendUInt16(1, to: &data)               // QCLASS = IN
        return data
    }

    /// 校验 DNS 响应是否合法，并确认至少返回一个 A Record
    nonisolated private static func validateDNSResponse(_ data: Data, transactionID: UInt16) -> Bool {
        guard data.count >= 12 else { return false }

        let responseID = Self.readUInt16(from: data, at: 0)
        let flags = Self.readUInt16(from: data, at: 2)
        let questionCount = Int(Self.readUInt16(from: data, at: 4))
        let answerCount = Int(Self.readUInt16(from: data, at: 6))
        let responseCode = flags & 0x000F
        let isResponse = (flags & 0x8000) != 0

        guard responseID == transactionID, isResponse, responseCode == 0, questionCount == 1, answerCount > 0 else {
            return false
        }

        var offset = 12

        for _ in 0..<questionCount {
            guard let nextOffset = Self.skipDNSName(in: data, from: offset),
                  nextOffset + 4 <= data.count else {
                return false
            }
            offset = nextOffset + 4
        }

        for _ in 0..<answerCount {
            guard let nextOffset = Self.skipDNSName(in: data, from: offset),
                  nextOffset + 10 <= data.count else {
                return false
            }

            let type = Self.readUInt16(from: data, at: nextOffset)
            let recordClass = Self.readUInt16(from: data, at: nextOffset + 2)
            let dataLength = Int(Self.readUInt16(from: data, at: nextOffset + 8))
            let rdataOffset = nextOffset + 10

            guard rdataOffset + dataLength <= data.count else {
                return false
            }

            if type == 1, recordClass == 1, dataLength == 4 {
                return true
            }

            offset = rdataOffset + dataLength
        }

        return false
    }

    /// 将域名编码为 DNS wire format
    nonisolated private static func encodeDomainName(_ domain: String) -> Data? {
        let normalized = domain.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        guard !normalized.isEmpty else { return nil }

        var data = Data()
        for label in normalized.split(separator: ".", omittingEmptySubsequences: true) {
            let bytes = Array(label.utf8)
            guard !bytes.isEmpty, bytes.count <= 63 else {
                return nil
            }
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        data.append(0)
        guard data.count <= 255 else { return nil }
        return data
    }

    nonisolated private static func skipDNSName(in data: Data, from offset: Int) -> Int? {
        var currentOffset = offset

        while currentOffset < data.count {
            let length = data[currentOffset]

            if length == 0 {
                return currentOffset + 1
            }

            if (length & 0xC0) == 0xC0 {
                guard currentOffset + 1 < data.count else { return nil }
                return currentOffset + 2
            }

            guard (length & 0xC0) == 0 else { return nil }
            let labelLength = Int(length)
            currentOffset += 1

            guard currentOffset + labelLength <= data.count else { return nil }
            currentOffset += labelLength
        }

        return nil
    }

    nonisolated private static func readUInt16(from data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    nonisolated private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

}

// Cancellation can arrive before the continuation is installed or while callbacks are pending.
nonisolated final class NetworkProbeOperation<Value: Sendable>: Sendable {
    private enum State {
        case pending
        case running(NWConnection, CheckedContinuation<Value, Never>)
        case finished(Value)
    }

    private let state = OSAllocatedUnfairLock(initialState: State.pending)

    func start(_ connection: NWConnection, continuation: CheckedContinuation<Value, Never>) {
        let completion = state.withLock { state -> Value? in
            switch state {
            case .pending:
                state = .running(connection, continuation)
                connection.start(queue: .global(qos: .userInitiated))
                return nil
            case .finished(let value):
                return .some(value)
            case .running:
                preconditionFailure("A network probe can only start once")
            }
        }
        if let completion {
            connection.cancel()
            continuation.resume(returning: completion)
        }
    }

    func finish(_ value: Value) {
        let running = state.withLock { state -> (NWConnection, CheckedContinuation<Value, Never>)? in
            switch state {
            case .pending:
                state = .finished(value)
                return nil
            case .running(let connection, let continuation):
                state = .finished(value)
                return (connection, continuation)
            case .finished:
                return nil
            }
        }
        if let (connection, continuation) = running {
            connection.cancel()
            continuation.resume(returning: value)
        }
    }
}
