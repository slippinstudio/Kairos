import AppKit
import SwiftUI

enum StandaloneNetworkTool: Hashable, Identifiable {
    case ipQuery
    case dnsTest
    case ipQuality

    var id: Self { self }

    var title: String {
        switch self {
        case .ipQuery: L10n.string("IP 查询")
        case .dnsTest: L10n.string("DNS 测试")
        case .ipQuality: L10n.string("IP 质量")
        }
    }

    var initialSize: NSSize {
        switch self {
        case .ipQuery: NSSize(width: 460, height: 62)
        case .dnsTest: NSSize(width: 460, height: 62)
        case .ipQuality: NSSize(width: 396, height: 92)
        }
    }
}

/// Borderless-look tool window that allows Escape to close only when explicitly allowed (idle pre-query state).
private final class DismissibleToolWindow: NSWindow {
    var canDismissWithEscape: () -> Bool = { false }

    override func cancelOperation(_ sender: Any?) {
        guard canDismissWithEscape() else { return }
        close()
    }
}

@MainActor
@Observable
private final class ToolWindowPresentationState {
    var presentationID = UUID()
}

/// Manages one reusable, content-adaptive standalone window per network diagnostic tool.
@MainActor
final class NetworkToolWindowController: NSObject, NSWindowDelegate {
    private var windows: [StandaloneNetworkTool: DismissibleToolWindow] = [:]
    private var windowTools: [ObjectIdentifier: StandaloneNetworkTool] = [:]
    private var presentationStates: [StandaloneNetworkTool: ToolWindowPresentationState] = [:]
    private var lastTargetSizes: [StandaloneNetworkTool: (phase: String, size: NSSize)] = [:]

    func present(_ tool: StandaloneNetworkTool) {
        let window = windows[tool] ?? makeWindow(for: tool)
        windows[tool] = window

        let currentPhase = StandaloneToolRootView.phaseSignature(for: tool)
        if !window.isVisible {
            let cachedSize = lastTargetSizes[tool]?.phase == currentPhase ? lastTargetSizes[tool]?.size : nil
            let size = cachedSize ?? initialPresentationSize(for: tool)
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
            window.center()
        }
        presentationStates[tool]?.presentationID = UUID()
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func initialPresentationSize(for tool: StandaloneNetworkTool) -> NSSize {
        switch tool {
        case .ipQuery:
            let vm = IPQueryViewModel.shared
            if vm.result != nil { return NSSize(width: 480, height: 480) }
            if vm.errorMessage != nil { return NSSize(width: 480, height: 124) }
            return tool.initialSize
        case .dnsTest:
            let vm = DNSTestViewModel.shared
            if vm.state == .testing { return NSSize(width: 460, height: 88) }
            if vm.state == .result { return NSSize(width: 680, height: 360) }
            if vm.errorMessage != nil { return NSSize(width: 460, height: 120) }
            return tool.initialSize
        case .ipQuality:
            let vm = IPQualityViewModel.shared
            if vm.isLoading { return NSSize(width: 480, height: 92) }
            if vm.result != nil { return NSSize(width: 760, height: 520) }
            if vm.errorMessage != nil { return NSSize(width: 460, height: 156) }
            return tool.initialSize
        }
    }

    private func makeWindow(for tool: StandaloneNetworkTool) -> DismissibleToolWindow {
        let size = tool.initialSize
        let window = DismissibleToolWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = tool.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        windowTools[ObjectIdentifier(window)] = tool

        let presentationState = ToolWindowPresentationState()
        presentationStates[tool] = presentationState

        let rootView = StandaloneToolRootView(
            tool: tool,
            presentationState: presentationState,
            onResize: { [weak self, weak window] targetSize, animated in
                guard let self, let window else { return }
                self.resizeWindow(window, toContentSize: targetSize, animated: animated)
            },
            onEscapePolicyChange: { [weak window] canDismiss in
                window?.canDismissWithEscape = { canDismiss }
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        return window
    }

    /// Resizes anchored at the window's top center so it expands cleanly downward and sideways.
    private func resizeWindow(_ window: NSWindow, toContentSize requested: NSSize, animated: Bool) {
        let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let maxWidth = visibleFrame.map { max(320, $0.width - 48) } ?? requested.width
        let maxHeight = visibleFrame.map { max(120, $0.height * 0.78) } ?? requested.height

        // With .fullSizeContentView, the requested size is the full window frame size (no extra titlebar height).
        let targetFrameSize = NSSize(
            width: min(max(320, requested.width.rounded()), maxWidth),
            height: min(max(60, requested.height.rounded()), maxHeight)
        )
        if let tool = windowTools[ObjectIdentifier(window)] {
            lastTargetSizes[tool] = (phase: StandaloneToolRootView.phaseSignature(for: tool), size: targetFrameSize)
        }
        let currentFrame = window.frame

        guard abs(currentFrame.width - targetFrameSize.width) > 1.5
                || abs(currentFrame.height - targetFrameSize.height) > 1.5 else {
            return
        }

        var originX = (currentFrame.midX - targetFrameSize.width / 2).rounded()
        var originY = (currentFrame.maxY - targetFrameSize.height).rounded()

        if let visibleFrame {
            originX = min(max(originX, visibleFrame.minX + 12), visibleFrame.maxX - targetFrameSize.width - 12)
            originY = max(originY, visibleFrame.minY + 12)
        }

        let newFrame = NSRect(origin: NSPoint(x: originX, y: originY), size: targetFrameSize)
        let shouldAnimate = animated && window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(newFrame, display: true, animate: shouldAnimate)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let tool = windowTools[ObjectIdentifier(window)] else { return }
        switch tool {
        case .dnsTest:
            let vm = DNSTestViewModel.shared
            if vm.state == .testing { vm.cancelTest() }
        case .ipQuality:
            let vm = IPQualityViewModel.shared
            if vm.isLoading, !vm.isCancelling { vm.cancelDetection() }
        case .ipQuery:
            break
        }
    }
}

private struct StandaloneToolRootView: View {
    let tool: StandaloneNetworkTool
    let presentationState: ToolWindowPresentationState
    let onResize: (NSSize, Bool) -> Void
    let onEscapePolicyChange: (Bool) -> Void

    @State private var ipQuery = IPQueryViewModel.shared
    @State private var dnsTest = DNSTestViewModel.shared
    @State private var ipQuality = IPQualityViewModel.shared
    @State private var qualityIdleHovered = false
    @State private var measuredHeight: CGFloat = 0
    @FocusState private var isCommandInputFocused: Bool

    var body: some View {
        Group {
            switch tool {
            case .ipQuery:
                ipQueryBody
            case .dnsTest:
                dnsTestBody
            case .ipQuality:
                ipQualityBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .buttonBorderShape(.capsule)
        .ignoresSafeArea()
        .containerBackground(.regularMaterial, for: .window)
        .overlay(alignment: .top) {
            ToastOverlay().padding(.top, 10)
        }
        .onAppear {
            syncEscapePolicy()
            requestResize(animated: false)
            restoreInputFocusIfNeeded()
        }
        .onChange(of: presentationState.presentationID) { _, _ in
            syncEscapePolicy()
            restoreInputFocusIfNeeded()
        }
        .onChange(of: escapeAllowed) { _, _ in
            syncEscapePolicy()
        }
        .onChange(of: phaseSignature) { _, _ in
            measuredHeight = 0
            // Dynamic-height states wait for onGeometryChange so the window resizes once, not twice.
            if fixedHeight != nil {
                requestResize(animated: true)
            }
        }
    }

    private func restoreInputFocusIfNeeded() {
        switch tool {
        case .ipQuery:
            if !ipQuery.isLoading { isCommandInputFocused = true }
        case .dnsTest:
            if dnsTest.state == .input { isCommandInputFocused = true }
        case .ipQuality:
            break
        }
    }

    static func phaseSignature(for tool: StandaloneNetworkTool) -> String {
        switch tool {
        case .ipQuery:
            let vm = IPQueryViewModel.shared
            return "ip-\(vm.isLoading)-\(vm.result != nil)-\(vm.errorMessage != nil)"
        case .dnsTest:
            let vm = DNSTestViewModel.shared
            return "dns-\(vm.state)-\(vm.errorMessage != nil)"
        case .ipQuality:
            let vm = IPQualityViewModel.shared
            return "quality-\(vm.isLoading)-\(vm.result != nil)-\(vm.errorMessage != nil)"
        }
    }

    private var escapeAllowed: Bool {
        switch tool {
        case .ipQuery:
            return !ipQuery.isLoading && ipQuery.result == nil && ipQuery.errorMessage == nil
        case .dnsTest:
            return dnsTest.state == .input && dnsTest.errorMessage == nil
        case .ipQuality:
            return !ipQuality.isLoading && ipQuality.result == nil && ipQuality.errorMessage == nil
        }
    }

    private var phaseSignature: String {
        switch tool {
        case .ipQuery:
            return "ip-\(ipQuery.isLoading)-\(ipQuery.result != nil)-\(ipQuery.errorMessage != nil)"
        case .dnsTest:
            return "dns-\(dnsTest.state)-\(dnsTest.errorMessage != nil)"
        case .ipQuality:
            return "quality-\(ipQuality.isLoading)-\(ipQuality.result != nil)-\(ipQuality.errorMessage != nil)"
        }
    }

    private var targetWidth: CGFloat {
        switch tool {
        case .ipQuery:
            return (ipQuery.result != nil || ipQuery.errorMessage != nil) ? 480 : 460
        case .dnsTest:
            switch dnsTest.state {
            case .result: return 680
            case .input, .testing: return 460
            }
        case .ipQuality:
            if ipQuality.result != nil { return 760 }
            if ipQuality.isLoading { return 480 }
            if ipQuality.errorMessage != nil { return 460 }
            return 396
        }
    }

    private var fixedHeight: CGFloat? {
        switch tool {
        case .ipQuery:
            return (ipQuery.result == nil && ipQuery.errorMessage == nil) ? 62 : nil
        case .dnsTest:
            if dnsTest.state == .input && dnsTest.errorMessage == nil { return 62 }
            if dnsTest.state == .testing { return 88 }
            return nil
        case .ipQuality:
            if ipQuality.isLoading { return 92 }
            if ipQuality.result == nil && ipQuality.errorMessage == nil { return 92 }
            return nil
        }
    }

    private func syncEscapePolicy() {
        onEscapePolicyChange(escapeAllowed)
    }

    private func requestResize(animated: Bool) {
        guard let height = fixedHeight ?? (measuredHeight > 0 ? measuredHeight : nil) else {
            return
        }
        onResize(NSSize(width: targetWidth, height: height), animated)
    }

    private func updateMeasuredHeight(_ height: CGFloat) {
        guard fixedHeight == nil, height > 20, abs(measuredHeight - height) > 1.5 else { return }
        measuredHeight = height
        onResize(NSSize(width: targetWidth, height: height), true)
    }

    // MARK: - IP Query

    private var ipQueryBody: some View {
        let hasDetails = ipQuery.result != nil || ipQuery.errorMessage != nil
        return Group {
            if hasDetails {
                KairosScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ipQueryCommandBar
                            .frame(height: 60)

                        VStack(alignment: .leading, spacing: 14) {
                            if let error = ipQuery.errorMessage {
                                ToolAlertBanner(style: .error, message: error)
                            }
                            if let result = ipQuery.result {
                                IPQueryResultContent(result: result)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 18)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        updateMeasuredHeight($0)
                    }
                }
            } else {
                ipQueryCommandBar
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var ipQueryCommandBar: some View {
        let trimmedEmpty = ipQuery.ipAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 10) {
            Group {
                if ipQuery.isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "network")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.purple)
                }
            }
            .frame(width: 22)

            TextField(L10n.string("输入 IP 地址"), text: $ipQuery.ipAddress)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .focused($isCommandInputFocused)
                .onChange(of: ipQuery.ipAddress) { _, _ in
                    if !ipQuery.isLoading { ipQuery.reset() }
                }

            if !ipQuery.ipAddress.isEmpty && !ipQuery.isLoading {
                Button {
                    ipQuery.ipAddress = ""
                    ipQuery.reset()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("清空"))
            }

            if ipQuery.isLoading {
                Text("查询中...")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
            } else {
                HazardActionButton(
                    title: "查询",
                    isDisabled: trimmedEmpty
                ) {
                    Task { await ipQuery.queryIP(ipQuery.ipAddress) }
                }
            }
        }
        .padding(.leading, 38)
        .padding(.trailing, 14)
    }

    // MARK: - DNS Test

    private var dnsTestBody: some View {
        Group {
            if dnsTest.state == .testing {
                ZStack {
                    DNSProgressBackdrop(progress: dnsTest.currentProgress?.overallProgress ?? 0)
                        .ignoresSafeArea()

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(dnsTest.dnsServer)
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                            if let progress = dnsTest.currentProgress {
                                Text(L10n.format("第 %lld/%lld 个域名 · 第 %lld/10 轮", progress.completedDomains + 1, progress.totalDomains, progress.currentRound))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.78))
                            } else {
                                Text("准备中...")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.78))
                            }
                        }

                        Spacer(minLength: 8)

                        Button("取消", action: dnsTest.cancelTest)
                            .buttonStyle(.glass)
                            .controlSize(.small)
                    }
                    .padding(.leading, 38)
                    .padding(.trailing, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if dnsTest.state == .result {
                KairosScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(dnsTest.dnsServer)
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            Spacer()
                            Button("清空", action: dnsTest.resetTest)
                                .buttonStyle(.glass)
                                .controlSize(.small)
                            HazardActionButton(title: "测试", showsReturnKeycap: false, action: dnsTest.startTest)
                        }
                        .padding(.leading, 22)

                        DNSTestCardView()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        updateMeasuredHeight($0)
                    }
                }
            } else if dnsTest.errorMessage != nil {
                VStack(alignment: .leading, spacing: 0) {
                    dnsTestCommandBar
                        .frame(height: 62)

                    if let error = dnsTest.errorMessage {
                        ToolAlertBanner(style: .error, message: error)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 12)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    updateMeasuredHeight($0)
                }
            } else {
                dnsTestCommandBar
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var dnsTestCommandBar: some View {
        let trimmedEmpty = dnsTest.dnsServer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 10) {
            Image(systemName: "network.badge.shield.half.filled")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.green)
                .frame(width: 22)

            TextField(L10n.string("例如: 223.5.5.5"), text: $dnsTest.dnsServer)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .focused($isCommandInputFocused)
                .onChange(of: dnsTest.dnsServer) { _, _ in
                    dnsTest.errorMessage = nil
                    if dnsTest.state == .result { dnsTest.resetTest() }
                }

            if !dnsTest.dnsServer.isEmpty {
                Button {
                    dnsTest.dnsServer = ""
                    dnsTest.errorMessage = nil
                    dnsTest.resetTest()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("清空"))
            }

            HazardActionButton(title: "测试", isDisabled: trimmedEmpty, action: dnsTest.startTest)
        }
        .padding(.leading, 38)
        .padding(.trailing, 14)
    }

    // MARK: - IP Quality

    private var ipQualityBody: some View {
        Group {
            if ipQuality.isLoading {
                ZStack {
                    DNSProgressBackdrop(progress: ipQuality.currentProgress)
                        .ignoresSafeArea()

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ipQuality.currentProgress, format: .percent.precision(.fractionLength(0)))
                                .font(.system(size: 18, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                            Text(ipQuality.isCancelling ? L10n.string("正在取消...") : ipQuality.currentTaskDescription)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        if !ipQuality.isCancelling {
                            Button("取消", action: ipQuality.cancelDetection)
                                .buttonStyle(.glass)
                                .controlSize(.small)
                        }
                    }
                    .padding(.leading, 38)
                    .padding(.trailing, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result = ipQuality.result {
                KairosScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(result.detectedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            HazardActionButton(title: "重新检测", showsReturnKeycap: false, action: ipQuality.startDetection)
                        }
                        .padding(.leading, 22)

                        if !ipQuality.sourceFailures.isEmpty {
                            ToolAlertBanner(style: .warning, messages: ipQuality.sourceFailures)
                        }

                        IPQualityCardCompletedView(result: result)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        updateMeasuredHeight($0)
                    }
                }
            } else if ipQuality.errorMessage != nil {
                VStack(alignment: .leading, spacing: 0) {
                    ipQualityIdleCard
                        .frame(height: 92)

                    if let error = ipQuality.errorMessage {
                        VStack(alignment: .leading, spacing: 8) {
                            ToolAlertBanner(style: .error, message: error)
                            if !ipQuality.sourceFailures.isEmpty {
                                ToolAlertBanner(style: .warning, messages: ipQuality.sourceFailures)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    updateMeasuredHeight($0)
                }
            } else {
                ipQualityIdleCard
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var ipQualityIdleCard: some View {
        ZStack {
            HazardStripeBackground(isHovered: qualityIdleHovered)
                .ignoresSafeArea()

            HStack(spacing: 12) {
                Image(systemName: "shield.checkered")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text("IP 质量")
                        .font(.system(size: 14, weight: .semibold))
                    Text("检测当前网络")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                HazardActionButton(title: "开始检测", action: ipQuality.startDetection)
            }
            .padding(.leading, 38)
            .padding(.trailing, 16)
        }
        .contentShape(Rectangle())
        .onHover { qualityIdleHovered = $0 }
        .onTapGesture { ipQuality.startDetection() }
    }
}
