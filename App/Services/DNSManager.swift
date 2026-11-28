//
//  DNSManager.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/26.
//

import CryptoKit
import Foundation
import Observation
import Security
import ServiceManagement
import SystemConfiguration

/// Manages the SMAppService LaunchDaemon and DNS operations exposed over XPC.
@MainActor
@Observable
final class DNSManager {
    static let shared = DNSManager()
    private static let registeredHelperFingerprintKey = "Kairos.RegisteredHelperFingerprint"

    var currentPrimaryDNS: String = "-"
    var currentSecondaryDNS: String = "-"
    enum HelperStatus: Equatable {
        case unsupportedSigning, notInstalled, requiresApproval, enabledUnhealthy(String?), healthy

        var isEnabled: Bool {
            switch self {
            case .enabledUnhealthy, .healthy: true
            default: false
            }
        }
    }

    private(set) var helperStatus: HelperStatus = .notInstalled {
        didSet {
            if oldValue.isEnabled != helperStatus.isEnabled || (oldValue == .healthy) != (helperStatus == .healthy) {
                NotificationCenter.default.post(name: .kairosHelperAvailabilityDidChange, object: nil)
            }
        }
    }
    var isHelperInstalled: Bool { helperStatus.isEnabled }
    private let teamIdentifier = DNSManager.currentTeamIdentifier()

    private let helperIdentifier = "studio.slippindylan.BrewKit.Kairos.helper"
    private let daemonPlistName = "studio.slippindylan.BrewKit.Kairos.helper.plist"
    private var helperConnection: NSXPCConnection?
    private var dnsConfigurationStore: SCDynamicStore?
    private enum HelperOperation { case idle, probing, mutating }
    private var helperOperation: HelperOperation = .idle
    private var pendingUnregistration: Task<Void, Error>?
    private var helperGeneration = 0
    var isChangingHelperRegistration: Bool { helperOperation == .mutating }
    private var hasAttemptedAutomaticRepair = false

    private var helperService: SMAppService {
        .daemon(plistName: daemonPlistName)
    }

    private var bundledHelperURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/\(helperIdentifier)")
    }

    private var bundledDaemonPlistURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchDaemons/\(daemonPlistName)")
    }

    private init() {
        checkHelperStatus()
        startObservingDNSConfiguration()
    }

    private func startObservingDNSConfiguration() {
        guard let store = SCDynamicStoreCreate(nil, "Kairos.DNS" as CFString, { _, _, _ in
            Task { @MainActor in
                DNSManager.shared.refreshCurrentDNS()
            }
        }, nil) else {
            reportDNSConfigurationError()
            return
        }
        guard SCDynamicStoreSetNotificationKeys(
            store,
            ["State:/Network/Global/DNS"] as CFArray,
            ["State:/Network/Service/[^/]+/DNS", "Setup:/Network/Service/[^/]+/DNS"] as CFArray
        ), SCDynamicStoreSetDispatchQueue(store, .main) else {
            reportDNSConfigurationError()
            return
        }
        dnsConfigurationStore = store
        refreshCurrentDNS()
    }

    private func reportDNSConfigurationError() {
        let message = String(cString: SCErrorString(SCError()))
        AppLogger.error("DNS configuration update failed: \(message)")
        ToastManager.shared.show(message, type: .error)
    }

    // MARK: - Helper Service

    func checkHelperStatus() {
        guard teamIdentifier != nil else {
            helperStatus = .unsupportedSigning
            return
        }
        switch helperService.status {
        case .enabled:
            if !helperStatus.isEnabled { helperStatus = .enabledUnhealthy(nil) }
        case .requiresApproval: helperStatus = .requiresApproval
        default: helperStatus = .notInstalled
        }
    }

    func openHelperApprovalSettings() {
        checkHelperStatus()
        guard helperStatus == .requiresApproval else { return }
        SMAppService.openSystemSettingsLoginItems()
    }

    func installHelper(completion: @escaping (Bool, Error?) -> Void) {
        changeHelperRegistration(completion: completion) { generation in
            guard FileManager.default.isExecutableFile(atPath: self.bundledHelperURL.path) else {
                throw HelperServiceError.missingBundledHelper(self.bundledHelperURL.path)
            }
            guard FileManager.default.fileExists(atPath: self.bundledDaemonPlistURL.path) else {
                throw HelperServiceError.missingLaunchDaemonPlist(self.bundledDaemonPlistURL.path)
            }
            if self.helperStatus == .requiresApproval {
                self.openHelperApprovalSettings()
                throw HelperServiceError.requiresApproval
            }
            if !self.isHelperInstalled { try self.registerHelper() }
            do {
                _ = try await self.verifyHelper(generation: generation, allowRepair: true)
            } catch {
                self.recordHelperHealthFailure(error)
                throw error
            }
        }
    }

    func uninstallHelper(completion: @escaping (Bool, Error?) -> Void) {
        changeHelperRegistration(completion: completion) { _ in
            self.invalidateHelperConnection()
            if self.helperService.status != .notRegistered {
                try await self.helperService.unregister()
            }
            self.clearRegisteredHelperFingerprint()
        }
    }

    private func changeHelperRegistration(
        completion: @escaping (Bool, Error?) -> Void,
        action: @escaping @MainActor (Int) async throws -> Void
    ) {
        checkHelperStatus()
        guard teamIdentifier != nil else {
            completion(false, HelperServiceError.unsupportedSigning)
            return
        }
        guard !isChangingHelperRegistration else {
            completion(false, HelperServiceError.operationInProgress)
            return
        }
        // Finish the system unregister already in flight, but revoke its permission to reinstall.
        let pendingUnregistration = self.pendingUnregistration
        self.pendingUnregistration = nil
        helperGeneration += 1
        let generation = helperGeneration
        helperOperation = .mutating
        hasAttemptedAutomaticRepair = false
        Task {
            let result: Result<Void, Error>
            if let pendingUnregistration {
                if case .failure(let error) = await pendingUnregistration.result {
                    AppLogger.warning(L10n.format("先前 Helper 注销失败：%@", error.localizedDescription))
                }
                checkHelperStatus()
            }
            do {
                try await action(generation)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            helperOperation = .idle
            checkHelperStatus()
            switch result {
            case .success: completion(true, nil)
            case .failure(let error): completion(false, error)
            }
        }
    }

    private func registerHelper() throws {
        let service = helperService
        do {
            try service.register()
        } catch {
            if service.status == .requiresApproval {
                clearRegisteredHelperFingerprint()
                throw HelperServiceError.requiresApproval
            }
            throw error
        }
        checkHelperStatus()
        // A new registration replaces any fingerprint left by an external removal.
        clearRegisteredHelperFingerprint()
        switch helperStatus {
        case .healthy, .enabledUnhealthy: break
        case .requiresApproval: throw HelperServiceError.requiresApproval
        default: throw HelperServiceError.registrationDidNotEnableService
        }
    }

    func validateHelperIfNeeded() {
        checkHelperStatus()
        guard case .enabledUnhealthy = helperStatus, helperOperation == .idle else { return }
        checkHelperHealth { result in
            if case .failure(let error) = result, !(error is CancellationError) {
                AppLogger.error(L10n.string("Helper 健康检查失败"), error: error)
            }
        }
    }

    func checkHelperHealth(completion: @escaping (Result<String, Error>) -> Void) {
        checkHelperStatus()
        guard isHelperInstalled else {
            completion(.failure(helperStatus == .unsupportedSigning
                ? HelperServiceError.unsupportedSigning : HelperServiceError.unavailable))
            return
        }
        guard helperOperation == .idle else {
            completion(.failure(HelperServiceError.operationInProgress))
            return
        }
        helperOperation = .probing
        let generation = helperGeneration
        Task {
            let result: Result<String, Error>
            do {
                let version = try await verifyHelper(generation: generation, allowRepair: !hasAttemptedAutomaticRepair)
                result = .success(version.shortVersion)
            } catch {
                result = .failure(error)
            }
            if generation == helperGeneration {
                helperOperation = .idle
                checkHelperStatus()
                if case .failure(let error) = result { recordHelperHealthFailure(error) }
            }
            completion(result)
        }
    }

    private func recordHelperHealthFailure(_ error: Error) {
        checkHelperStatus()
        if isHelperInstalled { helperStatus = .enabledUnhealthy(error.localizedDescription) }
    }

    private func verifyHelper(generation: Int, allowRepair: Bool) async throws -> HelperVersion {
        guard let bundledVersion = bundledHelperVersion() else {
            throw HelperServiceError.invalidBundledHelper
        }
        let fingerprint = try bundledHelperFingerprint()
        let runningVersion = try await probeHelper(generation: generation)
        guard generation == helperGeneration else { throw CancellationError() }
        checkHelperStatus()
        guard isHelperInstalled else { throw HelperServiceError.unavailable }
        let previousFingerprint = UserDefaults.standard.string(forKey: Self.registeredHelperFingerprintKey)
        let fingerprintChanged = previousFingerprint.map { $0 != fingerprint } ?? false
        if runningVersion == bundledVersion && !fingerprintChanged {
            UserDefaults.standard.set(fingerprint, forKey: Self.registeredHelperFingerprintKey)
            helperStatus = .healthy
            return runningVersion
        }

        helperStatus = .enabledUnhealthy(HelperServiceError.helperChanged.localizedDescription)
        guard allowRepair else { throw HelperServiceError.helperChanged }
        hasAttemptedAutomaticRepair = true
        AppLogger.warning(L10n.string("Helper 版本或已登记的指纹发生变化，正在重新注册"))
        invalidateHelperConnection()
        let unregister = Task { try await helperService.unregister() }
        pendingUnregistration = unregister
        let result = await unregister.result
        guard generation == helperGeneration else { throw CancellationError() }
        pendingUnregistration = nil
        try result.get()
        clearRegisteredHelperFingerprint()
        try registerHelper()
        return try await verifyHelper(generation: generation, allowRepair: false)
    }

    private func probeHelper(generation: Int) async throws -> HelperVersion {
        guard generation == helperGeneration else { throw CancellationError() }
        do {
            return try await runningHelperVersion()
        } catch {
            guard generation == helperGeneration else { throw CancellationError() }
            checkHelperStatus()
            guard isHelperInstalled else { throw error }
            return try await runningHelperVersion()
        }
    }

    private func runningHelperVersion() async throws -> HelperVersion {
        // An isolated probe can reconnect without interrupting concurrent DNS requests.
        guard let connection = makeHelperConnection() else { throw HelperServiceError.unavailable }
        defer { connection.invalidate() }
        let version: String = try await withCheckedThrowingContinuation { continuation in
            performHelperRequest(
                operation: "读取 Helper 版本", connection: connection, timeoutNanoseconds: 5_000_000_000,
                invoke: { $0.getVersion(reply: $1) }, completion: { continuation.resume(with: $0) }
            )
        }
        let build: String = try await withCheckedThrowingContinuation { continuation in
            performHelperRequest(
                operation: "读取 Helper 构建号", connection: connection, timeoutNanoseconds: 5_000_000_000,
                invoke: { $0.getBuildVersion(reply: $1) }, completion: { continuation.resume(with: $0) }
            )
        }
        return HelperVersion(shortVersion: version, buildVersion: build)
    }

    private func bundledHelperVersion() -> HelperVersion? {
        guard let information = CFBundleCopyInfoDictionaryForURL(
            bundledHelperURL as CFURL
        ) as? [String: Any],
        let shortVersion = Self.versionString(
            information["CFBundleShortVersionString"]
        ),
        let buildVersion = Self.versionString(
            information[kCFBundleVersionKey as String]
        ) else {
            return nil
        }
        return HelperVersion(shortVersion: shortVersion, buildVersion: buildVersion)
    }

    private static func versionString(_ value: Any?) -> String? {
        switch value {
        case let value as String where !value.isEmpty:
            return value
        case let value as NSNumber:
            return value.stringValue
        default:
            return nil
        }
    }

    private func bundledHelperFingerprint() throws -> String {
        let helperData = try Data(contentsOf: bundledHelperURL, options: .mappedIfSafe)
        let plistData = try Data(contentsOf: bundledDaemonPlistURL, options: .mappedIfSafe)
        var hasher = SHA256()
        hasher.update(data: helperData)
        hasher.update(data: plistData)
        return hasher.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func clearRegisteredHelperFingerprint() {
        UserDefaults.standard.removeObject(forKey: Self.registeredHelperFingerprintKey)
    }

    // MARK: - Helper Connection

    private func sharedHelperConnection() -> NSXPCConnection? {
        checkHelperStatus()
        guard isHelperInstalled else { return nil }
        if let helperConnection { return helperConnection }
        helperConnection = makeHelperConnection()
        return helperConnection
    }

    private func makeHelperConnection() -> NSXPCConnection? {
        guard let teamIdentifier else { return nil }
        let helperCodeSigningRequirement = "identifier \"\(helperIdentifier)\" and anchor apple generic "
            + "and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
        let connection = NSXPCConnection(machServiceName: helperIdentifier, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: DNSHelperProtocol.self)
        connection.setCodeSigningRequirement(helperCodeSigningRequirement)
        connection.invalidationHandler = { [weak self, weak connection] in
            Task { @MainActor [weak self] in
                guard let connection else { return }
                self?.handleConnectionLoss(connection, error: CocoaError(.xpcConnectionInvalid))
            }
        }
        connection.interruptionHandler = { [weak self, weak connection] in
            Task { @MainActor [weak self] in
                guard let connection else { return }
                self?.handleConnectionLoss(connection, error: CocoaError(.xpcConnectionInterrupted))
            }
        }

        connection.resume()
        return connection
    }

    private static func currentTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }

        var signingInformation: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &signingInformation) == errSecSuccess,
              let information = signingInformation as? [String: Any],
              let teamIdentifier = information[kSecCodeInfoTeamIdentifier as String] as? String,
              !teamIdentifier.isEmpty else {
            return nil
        }
        return teamIdentifier
    }

    private func invalidateHelperConnection() {
        helperConnection?.invalidate()
        helperConnection = nil
    }

    private func handleConnectionLoss(_ connection: NSXPCConnection, error: Error) {
        guard helperConnection === connection else { return }
        invalidateHelperConnection()
        recordHelperHealthFailure(HelperServiceError.xpcRequestFailed(error as NSError))
    }

    private func performHelperRequest<Response: Sendable>(
        operation: String,
        connection: NSXPCConnection? = nil,
        timeoutNanoseconds: UInt64 = 10_000_000_000,
        invoke: @escaping (DNSHelperProtocol, @escaping (Response) -> Void) -> Void,
        completion: @escaping (Result<Response, Error>) -> Void
    ) {
        let request = HelperRequest(completion: completion)

        guard let connection = connection ?? sharedHelperConnection() else {
            request.finish(.failure(helperStatus == .unsupportedSigning
                ? HelperServiceError.unsupportedSigning : HelperServiceError.unavailable))
            return
        }

        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self, weak connection] error in
            Task { @MainActor [weak self] in
                request.finish(
                    .failure(HelperServiceError.xpcRequestFailed(error as NSError))
                )
                guard let connection else { return }
                self?.handleConnectionLoss(connection, error: error)
            }
        }) as? DNSHelperProtocol else {
            request.finish(.failure(HelperServiceError.unavailable))
            handleConnectionLoss(connection, error: CocoaError(.xpcConnectionInvalid))
            return
        }

        request.timeoutTask = Task { @MainActor [weak request] in
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
            } catch {
                return
            }
            request?.finish(
                .failure(
                    HelperServiceError.requestTimedOut(operation)
                )
            )
        }

        invoke(proxy) { [weak self, weak connection] response in
            Task { @MainActor in
                request.finish(.success(response))
                if let self, let connection, self.helperConnection === connection,
                   case .enabledUnhealthy = self.helperStatus {
                    self.validateHelperIfNeeded()
                }
            }
        }
    }

    func getCurrentGateway() async throws -> (ip: String?, mac: String?) {
        try await withCheckedThrowingContinuation { continuation in
            performHelperRequest(
                operation: "读取当前网关",
                timeoutNanoseconds: 5_000_000_000,
                invoke: { proxy, reply in
                    proxy.getCurrentGateway { ip, mac, error in
                        reply((ip, mac, error))
                    }
                }
            ) { result in
                do {
                    let (ip, mac, message) = try result.get()
                    if let message { throw HelperServiceError.operationFailed(message) }
                    guard let ip else {
                        guard mac == nil else {
                            throw HelperServiceError.operationFailed("网关响应缺少 IP")
                        }
                        continuation.resume(returning: (nil, nil))
                        return
                    }
                    guard NetworkValidator.isValidIPv4(ip) else {
                        throw HelperServiceError.operationFailed("网关响应包含无效 IPv4 地址")
                    }
                    if let mac, mac != "-" {
                        guard let normalized = NetworkValidator.normalizeMAC(mac),
                              normalized != "02:00:00:00:00:00",
                              normalized != "00:00:00:00:00:00" else {
                            throw HelperServiceError.operationFailed("网关响应包含无效 MAC 地址")
                        }
                        continuation.resume(returning: (ip, normalized))
                    } else {
                        continuation.resume(returning: (ip, nil))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - DNS Operations

    func setDNS(
        interface: String,
        primaryDNS: String,
        secondaryDNS: String?,
        completion: @escaping (Bool, String?) -> Void
    ) {
        guard NetworkValidator.isValidIP(primaryDNS) else {
            completion(false, L10n.string("主 DNS 地址无效"))
            return
        }
        if let secondaryDNS, !secondaryDNS.isEmpty,
           !NetworkValidator.isValidIP(secondaryDNS) {
            completion(false, L10n.string("备用 DNS 地址无效"))
            return
        }

        guard isHelperInstalled else {
            completion(false, L10n.string("Helper 未安装"))
            return
        }

        performHelperRequest(
            operation: "设置 DNS",
            timeoutNanoseconds: 45_000_000_000,
            invoke: { proxy, reply in
                proxy.setDNS(
                    interface: interface,
                    primaryDNS: primaryDNS,
                    secondaryDNS: secondaryDNS
                ) { success, error in
                    reply((success, error))
                }
            }
        ) { [weak self] result in
            switch result {
            case .success(let (success, error)):
                if success {
                    self?.getCurrentDNS(interface: interface) { _ in }
                }
                completion(success, Self.localizedHelperMessage(error))
            case .failure(let error):
                completion(false, error.localizedDescription)
            }
        }
    }

    func clearDNS(interface: String, completion: @escaping (Bool, String?) -> Void) {
        guard isHelperInstalled else {
            completion(false, L10n.string("Helper 未安装"))
            return
        }

        performHelperRequest(
            operation: "清除 DNS",
            timeoutNanoseconds: 45_000_000_000,
            invoke: { proxy, reply in
                proxy.clearDNS(interface: interface) { success, error in
                    reply((success, error))
                }
            }
        ) { [weak self] result in
            switch result {
            case .success(let (success, error)):
                if success {
                    self?.getCurrentDNS(interface: interface) { _ in }
                }
                completion(success, Self.localizedHelperMessage(error))
            case .failure(let error):
                completion(false, error.localizedDescription)
            }
        }
    }

    func getCurrentDNS(interface: String, completion: @escaping ([String]) -> Void) {
        AppLogger.debug("获取当前 DNS 配置 - 接口: \(interface)")

        completion(refreshCurrentDNS())
    }

    @discardableResult
    private func refreshCurrentDNS() -> [String] {
        guard let store = dnsConfigurationStore else { return [] }
        let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString)
        if value == nil && SCError() != kSCStatusNoKey {
            reportDNSConfigurationError()
            return []
        }
        do {
            let servers = try DNSResolverConfiguration(value: value).servers
            currentPrimaryDNS = servers.first ?? "-"
            currentSecondaryDNS = servers.count > 1 ? servers[1] : "-"
            return servers
        } catch {
            AppLogger.error("Invalid system DNS configuration", error: error)
            ToastManager.shared.show(error.localizedDescription, type: .error)
            return []
        }
    }

    func flushDNSCache() {
        performHelperRequest(
            operation: "刷新 DNS 缓存",
            timeoutNanoseconds: 45_000_000_000,
            invoke: { proxy, reply in
                proxy.flushDNSCache(reply: reply)
            }
        ) { result in
            switch result {
            case .success(true):
                break
            case .success(false):
                AppLogger.error("DNS 缓存刷新失败")
            case .failure(let error):
                AppLogger.error("DNS 缓存刷新失败", error: error)
            }
        }
    }

    func flushDNSCacheForMaintenance() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            performHelperRequest(
                operation: "刷新 DNS 缓存",
                timeoutNanoseconds: 45_000_000_000,
                invoke: { proxy, reply in
                    proxy.flushDNSCache(reply: reply)
                }
            ) { result in
                switch result {
                case .success(let success):
                    if success {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: HelperServiceError.operationFailed("DNS cache flush"))
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func clearARPCache() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            performHelperRequest(
                operation: "清除 ARP 缓存",
                timeoutNanoseconds: 20_000_000_000,
                invoke: { proxy, reply in
                    proxy.clearARPCache { success, message in
                        reply((success, message))
                    }
                }
            ) { result in
                switch result {
                case .success(let (success, message)):
                    if success {
                        continuation.resume()
                    } else {
                        continuation.resume(
                            throwing: HelperServiceError.operationFailed(
                                Self.localizedHelperMessage(message) ?? "ARP cache clear"
                            )
                        )
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func refreshNetworkInterface(_ interface: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            performHelperRequest(
                operation: "刷新网络接口",
                invoke: { proxy, reply in
                    proxy.refreshNetworkInterface(interface: interface) { success, message in
                        reply((success, message))
                    }
                }
            ) { result in
                switch result {
                case .success(let (success, message)):
                    if success {
                        continuation.resume()
                    } else {
                        continuation.resume(
                            throwing: HelperServiceError.operationFailed(
                                Self.localizedHelperMessage(message) ?? "network interface refresh"
                            )
                        )
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func purgeInactiveMemory() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            performHelperRequest(
                operation: "清理非活跃内存",
                timeoutNanoseconds: 30_000_000_000,
                invoke: { proxy, reply in
                    proxy.purgeInactiveMemory { success, message in
                        reply((success, message))
                    }
                }
            ) { result in
                switch result {
                case .success(let (success, message)):
                    if success {
                        continuation.resume()
                    } else {
                        continuation.resume(
                            throwing: HelperServiceError.operationFailed(
                                Self.localizedHelperMessage(message) ?? "memory purge"
                            )
                        )
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func localizedHelperMessage(_ message: String?) -> String? {
        guard let message else { return nil }

        switch message {
        case "主 DNS 地址无效", "备用 DNS 地址无效", "无法创建网络配置",
             "无法获取网络服务", "无法应用 DNS 配置更改", "无法设置 DNS 协议配置",
             "无法清除 DNS 协议配置":
            return L10n.string(message)
        default:
            if let detail = message.removingPrefix("DNS_CACHE_FLUSH_AFTER_APPLY:") {
                return L10n.format("DNS 配置已应用，但缓存刷新失败：%@", detail)
            }
            if let interface = message.removingPrefix("未找到匹配的网络服务：") {
                return L10n.format("未找到匹配的网络服务：%@", interface)
            }
            if let interface = message.removingPrefix("未找到网络接口：") {
                return L10n.format("未找到网络接口：%@", interface)
            }
            if let detail = message.removingPrefix("无法刷新网络接口：") {
                return L10n.format("无法刷新网络接口：%@", detail)
            }
            return message
        }
    }
}

private extension String {
    func removingPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}

private enum HelperServiceError: LocalizedError {
    case missingBundledHelper(String)
    case missingLaunchDaemonPlist(String)
    case requiresApproval
    case registrationDidNotEnableService
    case unsupportedSigning, operationInProgress, invalidBundledHelper, helperChanged
    case unavailable
    case xpcRequestFailed(NSError)
    case requestTimedOut(String)
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingBundledHelper(let path):
            return L10n.format("Bundle 内缺少 Helper：%@", path)
        case .missingLaunchDaemonPlist(let path):
            return L10n.format("Bundle 内缺少 LaunchDaemon plist：%@", path)
        case .requiresApproval:
            return L10n.string("Helper 已注册，请在系统设置的登录项中批准")
        case .registrationDidNotEnableService:
            return L10n.string("Helper 注册完成，但服务尚未启用")
        case .unsupportedSigning: return L10n.string("请使用带有效团队签名的 Kairos 安装 Helper")
        case .operationInProgress: return L10n.string("Helper 操作进行中")
        case .invalidBundledHelper: return L10n.string("无法读取内置 Helper 的版本或指纹")
        case .helperChanged: return L10n.string("Helper 与当前应用版本不匹配")
        case .unavailable:
            return L10n.string("Helper 未启用或无法连接")
        case .xpcRequestFailed(let error):
            return L10n.format("Helper 通信失败：%@", "\(error.domain) (\(error.code)): \(error.localizedDescription)")
        case .requestTimedOut(let operation):
            return L10n.format("Helper %@超时，操作结果未知", L10n.string(operation))
        case .operationFailed(let message):
            return L10n.format("Helper 操作失败：%@", message)
        }
    }
}

private struct HelperVersion: Equatable, Sendable {
    let shortVersion: String
    let buildVersion: String
}

@MainActor
private final class HelperRequest<Response: Sendable> {
    var timeoutTask: Task<Void, Never>?

    private var isFinished = false
    private let completion: (Result<Response, Error>) -> Void

    init(completion: @escaping (Result<Response, Error>) -> Void) {
        self.completion = completion
    }

    func finish(_ result: Result<Response, Error>) {
        guard !isFinished else { return }
        isFinished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        completion(result)
    }
}

extension Notification.Name {
    static let kairosHelperAvailabilityDidChange = Notification.Name("Kairos.HelperAvailabilityDidChange")
}
