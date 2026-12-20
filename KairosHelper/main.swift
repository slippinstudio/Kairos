//
//  main.swift
//  KairosHelper
//
//  Created by SlippinDylan on 2025/12/26.
//
//  Registered as an SMAppService LaunchDaemon on macOS 26 and later.
//

import Foundation
import Security
import SystemConfiguration

/// Helper Tool 主程序入口
///
/// ## 设计说明
/// - 作为 launchd MachService 运行，接收主应用的 XPC 连接
/// - 使用 `disableSuddenTermination()` 防止系统在操作过程中强制终止
/// - 仅接受满足 Kairos App 签名要求的 XPC 客户端
/// - 保持运行并等待 launchd Mach service 连接
class HelperToolMain: NSObject {
    private var listener: NSXPCListener?
    private let connectionsLock = NSLock()
    private let dnsHelper = DNSHelper()
    private var connections = [NSXPCConnection]()

    func run() {
        guard let appCodeSigningRequirement = Self.peerCodeSigningRequirement(
            identifier: "studio.slippindylan.BrewKit.Kairos"
        ) else {
            NSLog("Unable to determine the Helper signing team; refusing to accept XPC connections")
            exit(EXIT_FAILURE)
        }

        // 防止系统突然终止（参考 ClashX.Meta）
        ProcessInfo.processInfo.disableSuddenTermination()

        // 创建 XPC Listener
        listener = NSXPCListener(machServiceName: "studio.slippindylan.BrewKit.Kairos.helper")
        listener?.setConnectionCodeSigningRequirement(appCodeSigningRequirement)
        listener?.delegate = self

        // 开始监听
        listener?.resume()

        // 保持运行，等待 XPC 连接
        // 注意：不设置超时退出，避免 launchd throttling
        RunLoop.current.run()
    }

    private static func peerCodeSigningRequirement(identifier: String) -> String? {
        guard let teamIdentifier = currentTeamIdentifier() else { return nil }
        return "identifier \"\(identifier)\" and anchor apple generic "
            + "and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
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
}

// MARK: - NSXPCListenerDelegate
extension HelperToolMain: NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        // 配置连接
        newConnection.exportedInterface = NSXPCInterface(with: DNSHelperProtocol.self)
        newConnection.exportedObject = dnsHelper

        // 处理连接中断
        // 注意：不在连接断开后自动退出，保持运行等待新连接
        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            guard let self, let newConnection else { return }
            self.connectionsLock.withLock {
                self.connections.removeAll { $0 === newConnection }
            }
        }

        connectionsLock.withLock { connections.append(newConnection) }
        newConnection.resume()

        return true
    }
}

class DNSHelper: NSObject, DNSHelperProtocol {
    private let version = DNSHelper.versionString(for: "CFBundleShortVersionString")
    private let buildVersion = DNSHelper.versionString(for: "CFBundleVersion")
    private let dnsWrites = DispatchQueue(label: "studio.slippindylan.KairosHelper.dnsWrites")

    func setDNS(interface: String, primaryDNS: String, secondaryDNS: String?, reply: @escaping (Bool, String?) -> Void) {
        guard isValidIPAddress(primaryDNS) else {
            reply(false, "主 DNS 地址无效")
            return
        }

        var servers = [primaryDNS]
        if let secondaryDNS, !secondaryDNS.isEmpty {
            guard isValidIPAddress(secondaryDNS) else {
                reply(false, "备用 DNS 地址无效")
                return
            }
            servers.append(secondaryDNS)
        }
        updateDNS(interface: interface, servers: servers, reply: reply)
    }

    func clearDNS(interface: String, reply: @escaping (Bool, String?) -> Void) {
        updateDNS(interface: interface, servers: nil, reply: reply)
    }

    private func updateDNS(interface: String, servers: [String]?, reply: @escaping (Bool, String?) -> Void) {
        dnsWrites.async {
            do {
                let prefs = try self.preferences()
                guard SCPreferencesLock(prefs, true) else {
                    throw systemConfigurationError("SCPreferencesLock")
                }
                defer { SCPreferencesUnlock(prefs) }
                SCPreferencesSynchronize(prefs)
                let service = try DNSServiceResolver.service(forBSDName: interface, in: prefs)
                let dns = try self.dnsProtocol(for: service)
                var config = try self.configuration(for: dns)
                config[kSCPropNetDNSServerAddresses as String] = servers
                guard SCNetworkProtocolSetConfiguration(dns, config as CFDictionary) else {
                    throw systemConfigurationError("SCNetworkProtocolSetConfiguration")
                }
                guard SCPreferencesCommitChanges(prefs) else {
                    throw systemConfigurationError("SCPreferencesCommitChanges")
                }
                guard SCPreferencesApplyChanges(prefs) else {
                    throw systemConfigurationError("SCPreferencesApplyChanges")
                }
            } catch {
                reply(false, error.localizedDescription)
                return
            }

            do {
                try self.flushCaches()
                reply(true, nil)
            } catch {
                reply(false, "DNS_CACHE_FLUSH_AFTER_APPLY:\(error.localizedDescription)")
            }
        }
    }

    private func preferences() throws -> SCPreferences {
        guard let prefs = SCPreferencesCreate(nil, "KairosHelper" as CFString, nil) else {
            throw systemConfigurationError("SCPreferencesCreate")
        }
        return prefs
    }

    private func dnsProtocol(for service: SCNetworkService) throws -> SCNetworkProtocol {
        guard let dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS) else {
            throw systemConfigurationError("SCNetworkServiceCopyProtocol")
        }
        return dns
    }

    private func configuration(for dns: SCNetworkProtocol) throws -> [String: Any] {
        guard let existing = SCNetworkProtocolGetConfiguration(dns) else {
            let code = SCError()
            guard code == kSCStatusNoKey || code == kSCStatusOK else {
                throw systemConfigurationError("SCNetworkProtocolGetConfiguration", code: code)
            }
            return [:]
        }
        guard let config = existing as? [String: Any] else {
            throw systemConfigurationError("SCNetworkProtocolGetConfiguration", code: Int32(kSCStatusInvalidArgument))
        }
        return config
    }

    func getDNS(interface: String, reply: @escaping ([String]) -> Void) {
        do {
            let service = try DNSServiceResolver.service(forBSDName: interface, in: preferences())
            let config = try configuration(for: dnsProtocol(for: service))
            let servers = try serverAddresses(in: config)
            if !servers.isEmpty {
                reply(servers)
                return
            }
            // Automatic addresses (including DHCP) are published under the service's state key.
            guard let id = SCNetworkServiceGetServiceID(service) else {
                throw systemConfigurationError("SCNetworkServiceGetServiceID")
            }
            guard let store = SCDynamicStoreCreate(nil, "KairosHelper" as CFString, nil, nil) else {
                throw systemConfigurationError("SCDynamicStoreCreate")
            }
            let key = SCDynamicStoreKeyCreateNetworkServiceEntity(nil, kSCDynamicStoreDomainState, id, kSCEntNetDNS)
            guard let value = SCDynamicStoreCopyValue(store, key) else {
                let code = SCError()
                guard code == kSCStatusNoKey else { throw systemConfigurationError("SCDynamicStoreCopyValue", code: code) }
                reply([])
                return
            }
            guard let state = value as? [String: Any] else {
                throw systemConfigurationError("getDNS(\(interface))", code: Int32(kSCStatusInvalidArgument))
            }
            reply(try serverAddresses(in: state))
        } catch {
            NSLog("getDNS(%@): %@", interface, error.localizedDescription)
            reply([])
        }
    }

    private func serverAddresses(in config: [String: Any]) throws -> [String] {
        guard let value = config[kSCPropNetDNSServerAddresses as String] else { return [] }
        guard let addresses = value as? [String] else {
            throw systemConfigurationError("ServerAddresses", code: Int32(kSCStatusInvalidArgument))
        }
        return addresses
    }

    func getCurrentGateway(reply: @escaping (String?, String?, String?) -> Void) {
        do {
            let gateway = try GatewayInfoReader().read()
            reply(gateway.ip, gateway.mac, nil)
        } catch {
            reply(nil, nil, error.localizedDescription)
        }
    }

    private func flushCaches() throws {
        try runCommand(at: "/usr/bin/dscacheutil", arguments: ["-flushcache"])
        try runCommand(at: "/usr/bin/killall", arguments: ["-HUP", "mDNSResponder"])
    }

    func flushDNSCache(reply: @escaping (Bool) -> Void) {
        do {
            try flushCaches()
            reply(true)
        } catch {
            NSLog("flushDNSCache: %@", error.localizedDescription)
            reply(false)
        }
    }

    func clearARPCache(reply: @escaping (Bool, String?) -> Void) {
        do {
            try runCommand(at: "/usr/sbin/arp", arguments: ["-d", "-a"])
            reply(true, nil)
        } catch {
            reply(false, error.localizedDescription)
        }
    }

    func refreshNetworkInterface(interface: String, reply: @escaping (Bool, String?) -> Void) {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
              let networkInterface = interfaces.first(where: {
                  (SCNetworkInterfaceGetBSDName($0) as String?) == interface
              }) else {
            reply(false, "未找到网络接口：\(interface)")
            return
        }

        guard SCNetworkInterfaceForceConfigurationRefresh(networkInterface) else {
            let message = systemConfigurationError("SCNetworkInterfaceForceConfigurationRefresh").localizedDescription
            reply(false, "无法刷新网络接口：\(message)")
            return
        }

        reply(true, nil)
    }

    func purgeInactiveMemory(reply: @escaping (Bool, String?) -> Void) {
        do {
            try runCommand(at: "/usr/sbin/purge", arguments: [])
            reply(true, nil)
        } catch {
            reply(false, error.localizedDescription)
        }
    }

    func getVersion(reply: @escaping (String) -> Void) {
        reply(version)
    }

    func getBuildVersion(reply: @escaping (String) -> Void) {
        reply(buildVersion)
    }

    private static func versionString(for key: String) -> String {
        switch Bundle.main.object(forInfoDictionaryKey: key) {
        case let value as String where !value.isEmpty:
            return value
        case let value as NSNumber:
            return value.stringValue
        default:
            return "unknown"
        }
    }

    private func isValidIPAddress(_ address: String) -> Bool {
        var ipv4Address = in_addr()
        if inet_pton(AF_INET, address, &ipv4Address) == 1 {
            return true
        }

        var ipv6Address = in6_addr()
        return inet_pton(AF_INET6, address, &ipv6Address) == 1
    }

    private func runCommand(at path: String, arguments: [String]) throws {
        let pipe = Pipe()
        defer { withExtendedLifetime(pipe) {} }
        let readFD = pipe.fileHandleForReading.fileDescriptor
        let writeFD = pipe.fileHandleForWriting.fileDescriptor
        guard fcntl(readFD, F_SETFL, O_NONBLOCK) != -1 else {
            throw commandError(path, "fcntl", code: errno)
        }
        var actions: posix_spawn_file_actions_t?
        var code = posix_spawn_file_actions_init(&actions)
        guard code == 0 else { throw commandError(path, "posix_spawn_file_actions_init", code: code) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        code = posix_spawn_file_actions_adddup2(&actions, writeFD, STDERR_FILENO)
        guard code == 0 else { throw commandError(path, "posix_spawn_file_actions_adddup2", code: code) }
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        guard argv.dropLast().allSatisfy({ $0 != nil }) else { throw commandError(path, "strdup", code: ENOMEM) }
        var pid: pid_t = 0
        code = argv.withUnsafeBufferPointer {
            posix_spawn(&pid, path, &actions, nil, $0.baseAddress, environ)
        }
        guard code == 0 else { throw commandError(path, "posix_spawn", code: code) }

        // Only this thread reaps the child. Its PID cannot be reused before the final signal.
        var status: Int32 = 0
        var reaped = false
        defer {
            if !reaped {
                kill(pid, SIGKILL)
                let child = pid
                DispatchQueue.global().async {
                    while waitpid(child, nil, 0) == -1 && errno == EINTR {}
                }
            }
        }

        let clock = ContinuousClock()
        var deadline = clock.now + .seconds(15)
        var timedOut = false
        var stderrBytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        func drainChunk() throws -> Bool {
            let count = read(readFD, &buffer, buffer.count)
            if count > 0 {
                stderrBytes.append(contentsOf: buffer.prefix(min(count, 4096 - stderrBytes.count)))
                return true
            }
            if count < 0, errno != EAGAIN, errno != EINTR { throw commandError(path, "read", code: errno) }
            return false
        }
        while true {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                reaped = true
                while stderrBytes.count < 4096, try drainChunk() {}
                break
            }
            if result == -1, errno != EINTR {
                if errno == ECHILD { reaped = true }
                throw commandError(path, "waitpid", code: errno)
            }
            if clock.now >= deadline {
                if timedOut {
                    // Reap off the request path after escalation.
                    throw commandError(path, "timeout", code: ETIMEDOUT)
                }
                kill(pid, SIGTERM)
                timedOut = true
                deadline = clock.now + .seconds(1)
            }
            if try !drainChunk() { usleep(10_000) }
        }
        if timedOut { throw commandError(path, "timeout", code: ETIMEDOUT) }
        guard status == 0 else {
            let signal = status & 0x7f
            let exitCode = signal == 0 ? status >> 8 : signal
            let domain = signal == 0 ? "ProcessExit" : "ProcessSignal"
            let detail = String(decoding: stderrBytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw diagnosticError(stage: path, domain: domain, code: exitCode, detail: detail)
        }
    }
}

private func commandError(_ path: String, _ stage: String, code: Int32) -> NSError {
    diagnosticError(stage: "\(path) \(stage)", domain: NSPOSIXErrorDomain, code: code, detail: String(cString: strerror(code)))
}

private func systemConfigurationError(_ stage: String, code: Int32 = SCError()) -> NSError {
    diagnosticError(stage: stage, domain: kCFErrorDomainSystemConfiguration as String,
                    code: code, detail: String(cString: SCErrorString(code)))
}

private func diagnosticError(stage: String, domain: String, code: Int32, detail: String) -> NSError {
    NSError(domain: domain, code: Int(code), userInfo: [
        NSLocalizedDescriptionKey: "\(stage) [\(domain) \(code)] \(detail)"
    ])
}

// 程序入口
let helper = HelperToolMain()
helper.run()
