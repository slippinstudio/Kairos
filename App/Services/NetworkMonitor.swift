//
//  NetworkMonitor.swift
//  Inlet
//
//  Created by SlippinDylan on 2025/12/26.
//

import Foundation
import SystemConfiguration
import AppKit
import CoreWLAN
import Observation
import Network
import UserNotifications

/// 网络监控服务（编排层）
///
/// ## 架构设计
/// - **编排层职责**: 协调各个服务，不包含具体实现逻辑
/// - **主线程隔离**: 所有状态更新在主线程，确保 UI 安全
/// - **后台处理**: 网络检测在后台队列执行，避免阻塞 UI
/// - **生命周期独立**: 通过 Environment 注入，生命周期由 App 管理
/// - **线程安全**: @MainActor 自动序列化所有状态访问
///
/// ## 依赖服务
/// - `RouterInfoService`: 路由器信息获取（IP/MAC/网络接口）
/// - `AppControlService`: 应用启动/退出控制
/// - `SceneMatchingEngine`: 网络场景匹配
/// - `DNSSceneMatchingEngine`: DNS 场景匹配
///
/// ## 使用方式
/// 1. 在 InletApp 中创建: `@State private var networkMonitor = NetworkMonitor()`
/// 2. 注入到视图层级: `.environment(networkMonitor)`
/// 3. 在 AppDelegate 中初始化: `networkMonitor.startMonitoring(...)`
@MainActor
@Observable
final class NetworkMonitor {
    // MARK: - Published State

    nonisolated enum GatewayIdentity: Sendable {
        case refreshing
        case identityUnavailable(ip: String?)
        case confirmed(ip: String, mac: String)
        case disconnected

        var permitsAppControl: Bool {
            switch self {
            case .confirmed, .disconnected: true
            case .refreshing, .identityUnavailable: false
            }
        }
    }

    nonisolated enum DNSApplicationStatus: Equatable, Sendable {
        case idle
        case applying
        case applied
        case failed(String)
    }

    private(set) var gatewayIdentity: GatewayIdentity = .refreshing
    private(set) var dnsApplicationStatus: DNSApplicationStatus = .idle
    var currentRouterIP: String {
        switch gatewayIdentity {
        case let .confirmed(ip, _): ip
        case let .identityUnavailable(ip): ip ?? "-"
        case .refreshing, .disconnected: "-"
        }
    }
    var currentRouterMAC: String {
        if case let .confirmed(_, mac) = gatewayIdentity { return mac }
        return "-"
    }
    var currentNetworkName: String = "-"
    var currentNetworkType: String = "-"
    var activeNetworks: [RouterInfoService.NetworkInfo] = []
    var matchedScenes: [NetworkScene] = []  // 当前匹配的场景列表

    // MARK: - Private Properties

    private var pathMonitor: NWPathMonitor?
    private var networkUpdateTask: Task<Void, Never>?
    private var pathStatus: NWPath.Status?
    private var helperStatusObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?
    private var scenes: [NetworkScene] = []
    private var dnsScenes: [DNSScene] = []
    private(set) var currentMatchedDNSScene: DNSScene?
    private var dnsApplicationState = DNSSceneApplicationState()
    private var appControlState = AppControlState()
    private var sceneMatchRevision: UInt64 = 0
    private var sceneMatchTask: Task<Void, Never>?
    private var sceneMatchRetryTask: Task<Void, Never>?
    private var hasPendingSceneMatch = false
    private var pendingSceneMatchTriggeredByNetworkChange = false
    private var pendingAppsToLaunch: Set<String> = []

    /// 上次通知的匹配场景 ID 集合（用于去重通知）
    ///
    /// ## 设计说明
    /// - 记录上一次发送"已匹配场景"通知时的场景 ID
    /// - 只有当匹配结果发生变化时才发送新通知
    /// - 避免 Tab 切换时重复发送相同内容的通知
    private var lastNotifiedMatchedSceneIDs: Set<UUID> = []

    // MARK: - Dependencies

    private let routerInfoService: RouterInfoService
    private let appControlService: AppControlService
    private let sceneMatchingEngine: SceneMatchingEngine
    private let dnsSceneMatchingEngine: DNSSceneMatchingEngine

    // MARK: - Initialization

    /// 轻量级初始化
    ///
    /// ## 设计说明
    /// - 不执行任何重度操作（如网络监听）
    /// - 实际监听在 `startMonitoring()` 中启动
    /// - 使用依赖注入模式，方便测试和解耦
    /// - Preview 环境中跳过服务初始化，避免超时
    ///
    /// - Parameters:
    ///   - routerInfoService: 路由器信息服务（默认创建新实例）
    ///   - appControlService: 应用控制服务
    ///   - sceneMatchingEngine: 场景匹配引擎（默认创建新实例）
    ///   - dnsSceneMatchingEngine: DNS 场景匹配引擎（默认创建新实例）
    init(
        routerInfoService: RouterInfoService = RouterInfoService(),
        appControlService: AppControlService? = nil,
        sceneMatchingEngine: SceneMatchingEngine = SceneMatchingEngine(),
        dnsSceneMatchingEngine: DNSSceneMatchingEngine = DNSSceneMatchingEngine()
    ) {
        self.routerInfoService = routerInfoService
        self.sceneMatchingEngine = sceneMatchingEngine
        self.dnsSceneMatchingEngine = dnsSceneMatchingEngine
        self.appControlService = appControlService ?? AppControlService(permissionManager: PermissionManager.shared)
        self.appControlService.onDelayedTermination = { [weak self] application in
            guard let self else { return }
            self.appControlState.recordQuit(.terminated(application))
            if self.pathMonitor != nil {
                self.requestSceneMatch(triggeredByNetworkChange: false)
            }
        }

        AppLogger.debug("NetworkMonitor 实例已创建（未启动监听）")
    }

    // MARK: - Public Methods - Scene Management

    /// 更新网络场景列表
    ///
    /// ## 设计说明
    /// - **变化检测**：比较新旧场景列表，只有真正变化时才触发场景匹配检查
    /// - **避免重复通知**：Tab 切换时加载相同数据不会触发通知
    ///
    /// - Parameter newScenes: 新的场景列表
    func updateScenes(_ newScenes: [NetworkScene]) {
        // 变化检测：比较新旧场景列表
        guard scenes != newScenes else {
            AppLogger.debug("📝 网络场景列表未变化，跳过检查")
            return
        }

        AppLogger.info("📝 更新网络场景列表: \(newScenes.count) 个场景")
        AppLogger.debug("场景详情: \(newScenes.map { "[\($0.name): \($0.isEnabled ? "启用" : "禁用")]" }.joined(separator: ", "))")

        self.scenes = newScenes
        requestSceneMatch(triggeredByNetworkChange: false)

        AppLogger.info("✅ 网络场景列表更新完成")
    }

    /// 更新 DNS 场景列表
    ///
    /// ## 设计说明
    /// - **变化检测**：比较新旧 DNS 场景列表，只有真正变化时才触发场景匹配检查
    /// - **避免重复操作**：Tab 切换时加载相同数据不会触发 DNS 配置
    ///
    /// - Parameter newScenes: 新的 DNS 场景列表
    func updateDNSScenes(_ newScenes: [DNSScene]) {
        // 变化检测：比较新旧 DNS 场景列表
        guard dnsScenes != newScenes else {
            AppLogger.debug("📝 DNS 场景列表未变化，跳过检查")
            return
        }

        AppLogger.info("📝 更新 DNS 场景列表: \(newScenes.count) 个场景")
        AppLogger.debug("DNS场景详情: \(newScenes.map { "[\($0.name): \($0.isEnabled ? "启用" : "禁用"), DNS=\($0.primaryDNS)]" }.joined(separator: ", "))")

        self.dnsScenes = newScenes
        // DNS 场景更新后重新检查匹配
        checkAndHandleDNSSceneMatch()

        AppLogger.info("✅ DNS 场景列表更新完成")
    }

    // MARK: - Public Methods - Monitoring Control

    /// 启动网络监控（应在 App 启动时调用一次）
    ///
    /// ## 参数
    /// - scenes: 网络场景配置列表
    /// - dnsScenes: DNS 场景配置列表
    ///
    /// ## 设计说明
    /// - 初始化网络监听器（NWPathMonitor）
    /// - 加载场景配置
    /// - 执行首次网络检测
    /// - **线程安全**: 在主线程执行，更新所有 @Published 属性
    ///
    /// ## 调用时机
    /// 建议在 `AppDelegate.applicationDidFinishLaunching` 中调用，
    /// 确保应用启动（包括作为登录项启动）时立即开始监控。
    func startMonitoring(scenes: [NetworkScene] = [], dnsScenes: [DNSScene] = []) {
        guard pathMonitor == nil else { return }
        AppLogger.info("🚀 启动网络监控")
        AppLogger.debug("配置: 网络场景=\(scenes.count), DNS场景=\(dnsScenes.count)")

        // 加载场景配置
        self.scenes = scenes
        self.dnsScenes = dnsScenes

        // 设置网络监听器
        setupNetworkMonitoring()

        helperStatusObserver = NotificationCenter.default.addObserver(
            forName: .inletHelperAvailabilityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleNetworkInfoUpdate()
            }
        }

        accessibilityObserver = NotificationCenter.default.addObserver(
            forName: .inletAccessibilityDidGrant,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.requestSceneMatch(triggeredByNetworkChange: false)
            }
        }

        AppLogger.info("✅ 网络监控已启动")
    }

    /// 停止网络监控
    func stopMonitoring() {
        AppLogger.info("🛑 停止网络监控")

        pathMonitor?.cancel()
        pathMonitor = nil
        networkUpdateTask?.cancel()
        networkUpdateTask = nil
        pathStatus = nil
        gatewayIdentity = .refreshing
        matchedScenes = []
        sceneMatchRevision += 1
        _ = dnsApplicationState.update(nil)
        currentMatchedDNSScene = nil
        dnsApplicationStatus = .idle
        if let helperStatusObserver {
            NotificationCenter.default.removeObserver(helperStatusObserver)
            self.helperStatusObserver = nil
        }
        if let accessibilityObserver {
            NotificationCenter.default.removeObserver(accessibilityObserver)
            self.accessibilityObserver = nil
        }
        // A sent launch/quit request cannot be withdrawn; retain its receipt, then stop the stale plan.
        sceneMatchRetryTask?.cancel()
        sceneMatchRetryTask = nil
        hasPendingSceneMatch = false
        pendingSceneMatchTriggeredByNetworkChange = false
        pendingAppsToLaunch.removeAll()
        appControlService.clearPendingTerminations()

        AppLogger.info("✅ 网络监控已停止")
    }

    // MARK: - Private Methods - Network Monitoring

    /// 设置网络监听器
    ///
    /// ## 实现说明
    /// - 使用 NWPathMonitor 监听网络状态变化
    /// - 监听器运行在专用后台队列（避免阻塞主线程）
    /// - 网络变化时触发异步更新
    private func setupNetworkMonitoring() {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        let queue = DispatchQueue(label: "studio.slippindylan.inlet.networkmonitor", qos: .userInitiated)

        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor else { return }
            Task { @MainActor in
                guard self.pathMonitor === monitor else { return }
                self.pathStatus = path.status
                self.scheduleNetworkInfoUpdate()
            }
        }

        monitor.start(queue: queue)
        AppLogger.debug("NWPathMonitor 已启动在后台队列")
    }

    private func scheduleNetworkInfoUpdate() {
        guard let pathStatus else { return }
        networkUpdateTask?.cancel()
        gatewayIdentity = .refreshing
        matchedScenes = []
        sceneMatchRevision += 1
        _ = dnsApplicationState.update(nil)
        currentMatchedDNSScene = nil
        dnsApplicationStatus = .idle
        sceneMatchRetryTask?.cancel()
        sceneMatchRetryTask = nil

        if pathStatus == .unsatisfied {
            publishNetworkInfo(.disconnected, networks: [])
            return
        }
        networkUpdateTask = Task {
            await updateNetworkInfoAsync(pathStatus: pathStatus)
        }
    }

    @concurrent private func updateNetworkInfoAsync(pathStatus: NWPath.Status) async {
        guard pathStatus == .satisfied else {
            await publishNetworkInfo(.identityUnavailable(ip: routerInfoService.getRouterIP()), networks: routerInfoService.getAllActiveNetworks())
            return
        }

        for delay in [0, 2, 5, 10] {
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                try Task.checkCancellation()
                let gateway = try await DNSManager.shared.getCurrentGateway()
                if let ip = gateway.ip, let mac = gateway.mac {
                    await publishNetworkInfo(.confirmed(ip: ip, mac: mac), networks: routerInfoService.getAllActiveNetworks())
                    return
                }
                let ip = gateway.ip ?? routerInfoService.getRouterIP()
                await publishNetworkInfo(.identityUnavailable(ip: ip), networks: routerInfoService.getAllActiveNetworks())
                if ip == nil { return }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                AppLogger.warning("无法通过 Helper 获取网关 MAC: \(error.localizedDescription)")
                let ip = routerInfoService.getRouterIP()
                await publishNetworkInfo(.identityUnavailable(ip: ip), networks: routerInfoService.getAllActiveNetworks())
                guard ip != nil, await DNSManager.shared.isHelperInstalled else { return }
            }
        }
    }

    private func publishNetworkInfo(_ identity: GatewayIdentity, networks: [RouterInfoService.NetworkInfo]) {
        guard !Task.isCancelled else { return }
        gatewayIdentity = identity
        activeNetworks = networks
        updateDisplayInfo()
        AppLogger.info("网络信息已更新: \(currentNetworkType), 路由器=\(currentRouterIP), MAC=\(currentRouterMAC)")
        requestSceneMatch(triggeredByNetworkChange: true)
        checkAndHandleDNSSceneMatch()
    }

    /// 更新显示信息
    private func updateDisplayInfo() {
        if activeNetworks.isEmpty {
            currentNetworkName = "-"
            currentNetworkType = "-"
        } else {
            // 网络类型显示所有接口的完整名称，用 + 分隔
            let types = activeNetworks.map { $0.displayName }.joined(separator: " + ")
            currentNetworkType = types

            // 网络名称不再使用，设置为空
            currentNetworkName = ""
        }
    }

    // MARK: - Private Methods - Scene Matching

    private func requestSceneMatch(triggeredByNetworkChange: Bool) {
        sceneMatchRevision += 1
        sceneMatchRetryTask?.cancel()
        sceneMatchRetryTask = nil
        hasPendingSceneMatch = true
        pendingSceneMatchTriggeredByNetworkChange =
            pendingSceneMatchTriggeredByNetworkChange || triggeredByNetworkChange

        guard sceneMatchTask == nil, gatewayIdentity.permitsAppControl else { return }

        sceneMatchTask = Task { [weak self] in
            await self?.processPendingSceneMatches()
        }
    }

    private func processPendingSceneMatches() async {
        while hasPendingSceneMatch && !Task.isCancelled && gatewayIdentity.permitsAppControl {
            hasPendingSceneMatch = false
            let triggeredByNetworkChange = pendingSceneMatchTriggeredByNetworkChange
            pendingSceneMatchTriggeredByNetworkChange = false

            await checkAndHandleSceneMatch(
                triggeredByNetworkChange: triggeredByNetworkChange
            )
        }

        sceneMatchTask = nil
        scheduleAppLaunchRetryIfNeeded()
    }

    private func scheduleAppLaunchRetryIfNeeded() {
        guard !pendingAppsToLaunch.isEmpty, !Task.isCancelled, gatewayIdentity.permitsAppControl else { return }

        sceneMatchRetryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }

            guard let self, !Task.isCancelled else { return }
            self.sceneMatchRetryTask = nil
            self.requestSceneMatch(triggeredByNetworkChange: false)
        }
    }

    /// 检查并处理网络场景匹配
    ///
    /// ## 功能说明
    /// 1. 使用 SceneMatchingEngine 匹配场景
    /// 2. 使用 AppControlService 执行应用控制操作
    /// 3. 发送用户通知反馈结果
    ///
    /// ## 通知策略
    /// - **网络变化触发**：始终发送通知（用户需要知道网络环境变化）
    /// - **场景配置变化触发**：只在匹配结果变化时发送通知
    ///
    /// - Parameter triggeredByNetworkChange: 是否由网络变化触发（决定通知策略）
    private func checkAndHandleSceneMatch(triggeredByNetworkChange: Bool) async {
        let revision = sceneMatchRevision
        let newMatches: [NetworkScene]
        switch gatewayIdentity {
        case let .confirmed(ip, mac):
            newMatches = sceneMatchingEngine.matchScenes(routerIP: ip, routerMAC: mac, availableScenes: scenes)
        case .disconnected:
            newMatches = []
        case .refreshing, .identityUnavailable:
            return
        }
        matchedScenes = newMatches
        var controlled: [String: AppControlApplication] = [:]
        var quitSuccessApps: [String] = []
        var quitFailedApps: [String] = []
        var launchSuccessApps: [String] = []
        var launchFailedApps: [String] = []
        var resolutionErrors: [String] = []
        var unresolvedProtectedIDs: Set<String> = []

        for reference in Set(newMatches.flatMap(\.controlApps)).sorted() {
            do {
                let application = try appControlService.resolve(reference)
                controlled[application.bundleIdentifier] = application
            } catch {
                // Unknown identity must not cause an active scene's closed app to be restored.
                AppLogger.error("无法解析场景应用: \(reference)", error: error)
                resolutionErrors.append(error.localizedDescription)
                quitFailedApps.append(AppControlPresentation.name(for: reference))
                let expandedPath = URL(fileURLWithPath: (reference as NSString).expandingTildeInPath).standardizedFileURL.path
                for (bundleID, closedApp) in appControlState.closedApplications {
                    if bundleID == reference ||
                        closedApp.name == reference ||
                        closedApp.url.lastPathComponent == reference ||
                        closedApp.url.standardizedFileURL.path == expandedPath {
                        unresolvedProtectedIDs.insert(bundleID)
                    }
                }
            }
        }
        if !resolutionErrors.isEmpty {
            Toast.error(resolutionErrors.joined(separator: "\n"))
        }

        let controlledIDs = Set(controlled.keys)
        pendingAppsToLaunch.subtract(controlledIDs.union(unresolvedProtectedIDs))
        appControlState.resetRestorationAttempts(controlledIDs: controlledIDs)

        for application in controlled.values.sorted(by: { $0.bundleIdentifier < $1.bundleIdentifier }) {
            guard !Task.isCancelled, revision == sceneMatchRevision else { return }
            do {
                let outcome = try await appControlService.quit(application) {
                    revision == self.sceneMatchRevision && self.gatewayIdentity.permitsAppControl
                }
                appControlState.recordQuit(outcome)
                switch outcome {
                case .alreadyStopped:
                    break
                case .terminated:
                    quitSuccessApps.append(application.name)
                case .partiallyTerminated(_, let error):
                    if !(error is CancellationError) {
                        quitFailedApps.append(application.name)
                        AppLogger.error("部分应用进程退出失败: \(application.name)", error: error)
                        Toast.error(error.localizedDescription)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                quitFailedApps.append(application.name)
                AppLogger.error("退出应用失败: \(application.name)", error: error)
                Toast.error(error.localizedDescription)
            }
            guard !Task.isCancelled, revision == sceneMatchRevision else { return }
        }

        for application in appControlState.applicationsToRestore(controlledIDs: controlledIDs.union(unresolvedProtectedIDs)) {
            guard !Task.isCancelled, revision == sceneMatchRevision else { return }
            let identifier = application.bundleIdentifier
            do {
                try await appControlService.launch(application)
                // Record the real effect even if a newer scene arrived while awaiting launch.
                appControlState.recordRestoration(application)
                launchSuccessApps.append(application.name)
                pendingAppsToLaunch.remove(identifier)
            } catch is CancellationError {
                return
            } catch {
                launchFailedApps.append(application.name)
                AppLogger.error("恢复应用失败: \(application.name)", error: error)
                Toast.error(error.localizedDescription)
                if appControlState.recordRestorationFailure(application) {
                    pendingAppsToLaunch.insert(identifier)
                } else {
                    pendingAppsToLaunch.remove(identifier)
                }
            }
            guard !Task.isCancelled, revision == sceneMatchRevision else { return }
        }

        sendAppControlNotification(
            matchedScenes: newMatches,
            quitSuccess: quitSuccessApps,
            quitFailed: quitFailedApps,
            launchSuccess: launchSuccessApps,
            launchFailed: launchFailedApps,
            triggeredByNetworkChange: triggeredByNetworkChange
        )
    }

    /// 发送应用控制结果通知
    ///
    /// - Parameters:
    ///   - matchedScenes: 匹配的场景列表
    ///   - quitSuccess: 成功退出的应用列表
    ///   - quitFailed: 退出失败的应用列表
    ///   - launchSuccess: 成功启动的应用列表
    ///   - launchFailed: 启动失败的应用列表
    ///   - triggeredByNetworkChange: 是否由网络变化触发
    ///
    /// ## 通知策略
    /// - **有应用操作时**：始终发送通知（用户需要知道应用被启动/退出）
    /// - **无应用操作但有匹配场景时**：
    ///   - 网络变化触发：发送通知（用户需要知道网络环境变化）
    ///   - 场景配置变化触发：只在匹配结果变化时发送通知（避免重复）
    /// - **无匹配场景且无操作**：不发送通知
    ///
    /// ## 优化说明
    /// - 使用 NotificationCoordinator 统一管理通知
    /// - 内置 2 秒防抖机制，短时间内多次触发只发送最后一次
    /// - 使用 .active 级别确保有声音提示
    /// - **匹配结果变化检测**：记录上次通知的场景 ID，避免重复通知
    private func sendAppControlNotification(
        matchedScenes: [NetworkScene],
        quitSuccess: [String],
        quitFailed: [String],
        launchSuccess: [String],
        launchFailed: [String],
        triggeredByNetworkChange: Bool
    ) {
        let totalOperations = quitSuccess.count + quitFailed.count + launchSuccess.count + launchFailed.count

        // 没有任何应用操作
        if totalOperations == 0 {
            // 如果有匹配的场景，检查是否需要发送通知
            if !matchedScenes.isEmpty {
                let currentSceneIDs = Set(matchedScenes.map { $0.id })

                // 变化检测：比较当前匹配结果与上次通知的结果
                let hasMatchChanged = currentSceneIDs != lastNotifiedMatchedSceneIDs

                // 决定是否发送通知
                // 1. 网络变化触发 + 匹配结果变化 → 发送通知
                // 2. 场景配置变化触发 + 匹配结果变化 → 发送通知
                // 3. 匹配结果未变化 → 不发送通知（避免重复）
                if hasMatchChanged {
                    let sceneNames = matchedScenes.map { $0.name }
                    NotificationCoordinator.shared.notifySceneMatchedNoAction(sceneNames: sceneNames)

                    // 更新上次通知的匹配结果
                    lastNotifiedMatchedSceneIDs = currentSceneIDs

                    AppLogger.debug("📣 发送场景匹配通知（匹配结果变化）: \(sceneNames.joined(separator: ", "))")
                } else {
                    AppLogger.debug("📣 跳过场景匹配通知（匹配结果未变化）")
                }
            } else {
                // 无匹配场景，清空上次通知记录
                if !lastNotifiedMatchedSceneIDs.isEmpty {
                    lastNotifiedMatchedSceneIDs = []
                    AppLogger.debug("📣 清空场景匹配通知记录（无匹配场景）")
                }
            }
            return
        }

        // 有应用操作，始终发送通知
        let failedCount = quitFailed.count + launchFailed.count
        let successCount = quitSuccess.count + launchSuccess.count

        // 更新上次通知的匹配结果
        lastNotifiedMatchedSceneIDs = Set(matchedScenes.map { $0.id })

        if failedCount == 0 {
            // ✅ 全部成功
            NotificationCoordinator.shared.notifySceneSwitchSuccess(
                quitApps: quitSuccess,
                launchApps: launchSuccess
            )
        } else {
            // ⚠️ 部分或全部失败
            NotificationCoordinator.shared.notifySceneSwitchFailure(
                quitFailed: quitFailed,
                launchFailed: launchFailed,
                successCount: successCount
            )
        }
    }

    // MARK: - Private Methods - DNS Scene Matching

    func retryCurrentDNSScene() {
        checkAndHandleDNSSceneMatch()
    }

    private func checkAndHandleDNSSceneMatch() {
        guard case let .confirmed(ip, mac) = gatewayIdentity else {
            currentMatchedDNSScene = nil
            _ = dnsApplicationState.update(nil)
            dnsApplicationStatus = .idle
            return
        }
        currentMatchedDNSScene = dnsSceneMatchingEngine.matchDNSScene(
            routerIP: ip,
            routerMAC: mac,
            availableScenes: dnsScenes
        )

        let configuration = currentMatchedDNSScene.flatMap { scene in
            activeNetworks.isEmpty ? nil : DNSSceneApplicationState.Configuration(
                routerIP: ip,
                routerMAC: mac.lowercased(),
                primaryDNS: scene.primaryDNS,
                secondaryDNS: scene.secondaryDNS,
                interfaces: Array(Set(activeNetworks.map(\.interface))).sorted()
            )
        }
        if let pending = dnsApplicationState.update(configuration) {
            applyDNSConfiguration(pending)
        } else if configuration == nil {
            dnsApplicationStatus = .idle
        } else if dnsApplicationState.inFlight == nil, dnsApplicationState.applied == configuration {
            dnsApplicationStatus = .applied
        }
    }

    private func applyDNSConfiguration(_ configuration: DNSSceneApplicationState.Configuration) {
        let revision = dnsApplicationState.revision
        dnsApplicationStatus = .applying
        Task { @MainActor in
            var failures: [String] = []
            for interface in configuration.interfaces {
                guard dnsApplicationState.canContinue(configuration, revision: revision) else { break }
                let result: (Bool, String?) = await withCheckedContinuation { continuation in
                    DNSManager.shared.setDNS(
                        interface: interface,
                        primaryDNS: configuration.primaryDNS,
                        secondaryDNS: configuration.secondaryDNS.isEmpty ? nil : configuration.secondaryDNS
                    ) { success, error in
                        continuation.resume(returning: (success, error))
                    }
                }
                if !result.0 {
                    failures.append("\(interface): \(result.1 ?? L10n.string("无法应用 DNS 配置更改"))")
                }
            }
            let isCurrent = dnsApplicationState.canContinue(configuration, revision: revision)
            if !failures.isEmpty {
                let message = failures.joined(separator: "\n")
                AppLogger.error(message)
                ToastManager.shared.show(message, type: .error)
            }
            let pending = dnsApplicationState.finish(configuration, succeeded: failures.isEmpty && isCurrent)
            if let pending {
                applyDNSConfiguration(pending)
            } else if isCurrent {
                dnsApplicationStatus = failures.isEmpty ? .applied : .failed(failures.joined(separator: "\n"))
            } else if currentMatchedDNSScene == nil || dnsApplicationState.desired == nil {
                dnsApplicationStatus = .idle
            }
        }
    }
}
