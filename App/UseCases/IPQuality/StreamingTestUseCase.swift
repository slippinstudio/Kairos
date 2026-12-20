//
//  StreamingTestUseCase.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/31.
//  Refactored from IPQualityViewModel.swift - Streaming service testing logic
//
//  ## 2026/01/07 重构
//  - 提取通用测试方法 `testService`，减少重复代码
//  - 统一错误处理和日志记录
//  - 使用配置化方式定义测试参数
//

import Foundation

/// 流媒体测试用例 - 负责测试各种流媒体服务的可用性
///
/// ## 2026/01/07 重构
/// - 使用通用 `testService` 方法减少代码重复
/// - 7 个服务的测试逻辑从 ~200 行减少到 ~100 行
@MainActor
class StreamingTestUseCase {
    private let session: URLSession
    private let userAgent: String
    private let dnsCheck: @Sendable (String) async throws -> DNSChecker.UnlockType

    /// 默认失败状态
    nonisolated static let failedStatus = StreamingStatus(available: false, region: nil, unlockType: nil)

    init(
        session: URLSession,
        userAgent: String,
        dnsCheck: @escaping @Sendable (String) async throws -> DNSChecker.UnlockType = { try await DNSChecker.checkDomain($0) }
    ) {
        self.session = session
        self.userAgent = userAgent
        self.dnsCheck = dnsCheck
    }

    // MARK: - Public API

    func testTikTok(ip: String) async throws -> StreamingStatus {
        try await testService(
            name: "TikTok",
            domain: "tiktok.com",
            testURL: "https://www.tiktok.com/",
            regionPattern: #/"region":"([^"\\]+)"/#
        )
    }

    func testDisney(ip: String) async throws -> StreamingStatus {
        try await testService(
            name: "Disney+",
            domain: "disneyplus.com",
            testURL: "https://www.disneyplus.com/"
        )
    }

    func testNetflix(ip: String) async throws -> StreamingStatus {
        try await testService(
            name: "Netflix",
            domain: "netflix.com",
            testURL: "https://www.netflix.com/title/81280792",
            regionPattern: #/"country":"([^"\\]+)"/#
        )
    }

    func testYouTube(ip: String) async throws -> StreamingStatus {
        try await testService(
            name: "YouTube",
            domain: "youtube.com",
            testURL: "https://www.youtube.com/premium"
        )
    }

    func testAmazonPrime(ip: String) async throws -> StreamingStatus {
        try await testService(
            name: "Amazon Prime",
            domain: "primevideo.com",
            testURL: "https://www.primevideo.com/"
        )
    }

    func testSpotify(ip: String) async throws -> StreamingStatus {
        try await testService(
            name: "Spotify",
            domain: "spotify.com",
            testURL: "https://www.spotify.com/"
        )
    }

    func testChatGPT(ip: String) async throws -> StreamingStatus {
        try await testService(
            name: "ChatGPT",
            domain: "openai.com",
            testURL: "https://chat.openai.com/",
            blockedKeywords: ["not available", "Access denied"]
        )
    }

    // MARK: - Generic Test Method

    /// 通用流媒体服务测试方法
    ///
    /// ## 2026/01/07 重构
    /// - 统一了所有流媒体测试的逻辑
    /// - 支持可选的区域提取和阻止检测
    ///
    /// - Parameters:
    ///   - name: 服务名称（用于日志）
    ///   - domain: DNS 检查域名
    ///   - testURL: 测试 URL
    ///   - regionPattern: 可选的区域提取正则表达式
    ///   - blockedKeywords: 可选的阻止关键词列表
    /// - Returns: 流媒体状态
    private func testService(
        name: String,
        domain: String,
        testURL: String,
        regionPattern: Regex<(Substring, Substring)>? = nil,
        blockedKeywords: [String]? = nil
    ) async throws -> StreamingStatus {
        // 1. DNS 检查
        let unlockType = try await dnsCheck(domain)

        // 2. 创建请求
        guard let url = URL(string: testURL) else {
            throw URLError(.badURL)
        }

        let request = URLRequest(url: url).withStandardHeaders(userAgent: userAgent)

        // 3. 发起请求
        do {
            let (data, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }

            if httpResponse.statusCode == 429 || (500...599).contains(httpResponse.statusCode) {
                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"])
            }

            // 4. 检查状态码（禁止响应被降级为明文 HTTP）
            if httpResponse.statusCode == 200 {
                guard !data.isEmpty,
                      httpResponse.url?.scheme?.lowercased() != "http" else {
                    return Self.failedStatus
                }
                let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)

                // 5. 检查是否被阻止
                if let keywords = blockedKeywords {
                    guard let html else { return Self.failedStatus }
                    for keyword in keywords where html.localizedCaseInsensitiveContains(keyword) {
                        return Self.failedStatus
                    }
                }

                // 6. 尝试提取区域；若该服务要求提取区域却未命中，避免将通用 200 页面误判为可用
                var region: String?
                if let pattern = regionPattern {
                    guard let html, let extracted = extractRegion(from: html, pattern: pattern) else {
                        return Self.failedStatus
                    }
                    region = extracted
                }

                return StreamingStatus(
                    available: true,
                    region: region?.uppercased(),
                    unlockType: unlockType.displayName
                )
            } else if [403, 404, 451].contains(httpResponse.statusCode) {
                return Self.failedStatus
            }
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"])
        } catch {
            try Task.checkCancellation()
            AppLogger.error("❌ [\(name)] 网络请求失败: \(error.localizedDescription)")
            throw error
        }

    }

    // MARK: - Helper Methods

    /// 使用 Swift Regex 提取区域信息
    private func extractRegion(from html: String, pattern: Regex<(Substring, Substring)>) -> String? {
        guard let match = html.firstMatch(of: pattern) else {
            AppLogger.debug("未能从 HTML 中提取区域信息")
            return nil
        }
        return String(match.1)
    }
}
