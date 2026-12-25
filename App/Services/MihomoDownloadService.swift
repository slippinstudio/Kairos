//
//  MihomoDownloadService.swift
//  Kairos
//
//  Created by SlippinDylan on 2026/01/08.
//

import CryptoKit
import Foundation

nonisolated final class MihomoDownloadService: Sendable {
    struct DownloadedKernel: Sendable {
        fileprivate let directory: URL

        var path: String { directory.appendingPathComponent("kernel").path }

        @concurrent func cleanup() async {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                AppLogger.warning("清理临时目录失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Types

    /// 下载进度回调
    typealias ProgressHandler = @Sendable (Double?) -> Void

    /// 下载状态
    enum DownloadState: Sendable {
        case idle
        case fetching          // 正在获取版本信息
        case downloading       // 正在下载
        case decompressing     // 正在解压
        case completed         // 完成
        case failed(Error)     // 失败
    }

    /// GitHub Release Asset 模型
    struct GitHubAsset: Codable, Sendable {
        let name: String
        let browserDownloadUrl: String
        let size: Int
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadUrl = "browser_download_url"
            case size
            case digest
        }
    }

    /// GitHub Release 模型
    struct GitHubRelease: Codable, Sendable {
        let tagName: String
        let prerelease: Bool
        let assets: [GitHubAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case prerelease
            case assets
        }
    }

    private struct GitHubAPIErrorBody: Decodable {
        let message: String?
    }

    /// In-memory ETag cache so unchanged release checks return 304 without consuming GitHub's rate limit.
    nonisolated final class ReleaseCache: @unchecked Sendable {
        struct Entry: Sendable {
            let etag: String
            let releases: [GitHubRelease]
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func entry(owner: String, repo: String) -> Entry? {
            let key = Self.cacheKey(owner: owner, repo: repo)
            return lock.withLock { entries[key] }
        }

        func store(etag: String, releases: [GitHubRelease], owner: String, repo: String) {
            let key = Self.cacheKey(owner: owner, repo: repo)
            lock.withLock {
                entries[key] = Entry(etag: etag, releases: releases)
            }
        }

        private static func cacheKey(owner: String, repo: String) -> String {
            "\(owner.lowercased())/\(repo.lowercased())"
        }
    }

    // MARK: - Properties

    /// GitHub API URL 前缀
    private let githubAPIBase = "https://api.github.com/repos"

    private let releaseCache = ReleaseCache()

    /// 最大重试次数
    private let maxRetryCount = 3

    /// 重试延迟（秒）
    private let retryDelay: UInt64 = 2_000_000_000  // 2秒

    @concurrent func downloadLatestKernel(
        releasesURL: String,
        filenameTemplate: String,
        progressHandler: ProgressHandler? = nil
    ) async throws -> DownloadedKernel {
        try Task.checkCancellation()
        let template = filenameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else { throw MihomoDownloadError.emptyFilenameTemplate }
        AppLogger.info("开始下载最新 Mihomo 内核")
        AppLogger.debug("Releases URL: \(releasesURL)")
        AppLogger.debug("文件名模板: \(filenameTemplate)")

        // 1. 解析 GitHub 仓库信息
        let (owner, repo) = try parseGitHubURL(releasesURL)
        AppLogger.debug("解析仓库信息: owner=\(owner), repo=\(repo)")

        // 2. 获取最新预发布版本
        let release = try await fetchLatestPrerelease(owner: owner, repo: repo)
        AppLogger.info("找到预发布版本: \(release.tagName)")

        // 3. 查找匹配的 asset
        guard let asset = findMatchingAsset(release: release, filenameTemplate: template) else {
            throw MihomoDownloadError.assetNotFound(filenameTemplate)
        }
        AppLogger.info("找到匹配的文件: \(asset.name) (\(formatFileSize(asset.size)))")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kairos_mihomo_download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let kernel = DownloadedKernel(directory: directory)
        do {
            let archive = directory.appendingPathComponent("kernel.gz")
            try await downloadAsset(asset: asset, to: archive, progressHandler: progressHandler)
            try verifyAssetDigest(at: archive, expectedDigest: asset.digest)
            try decompressGzip(at: archive, to: URL(fileURLWithPath: kernel.path))
            try Task.checkCancellation()
            return kernel
        } catch {
            await kernel.cleanup()
            throw error
        }
    }

    private func parseGitHubURL(_ url: String) throws -> (owner: String, repo: String) {
        let input = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: input),
              components.scheme?.lowercased() == "https", components.host?.lowercased() == "github.com",
              components.user == nil, components.password == nil, components.port == nil else {
            throw MihomoDownloadError.invalidGitHubURL(input)
        }
        var path = components.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/releases") && path.split(separator: "/").count == 3 {
            path.removeLast("/releases".count)
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard parts.count == 3, parts.first == "", parts.dropFirst().allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".." && part.unicodeScalars.allSatisfy(allowed.contains)
        }) else { throw MihomoDownloadError.invalidGitHubURL(input) }
        return (String(parts[1]), String(parts[2]))
    }

    /// 获取最新预发布版本
    private func fetchLatestPrerelease(owner: String, repo: String) async throws -> GitHubRelease {
        let apiURL = "\(githubAPIBase)/\(owner)/\(repo)/releases"

        guard let url = URL(string: apiURL) else {
            throw MihomoDownloadError.invalidGitHubURL(apiURL)
        }

        AppLogger.debug("请求 GitHub API: \(apiURL)")

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Kairos/1.0", forHTTPHeaderField: "User-Agent")

        let cached = releaseCache.entry(owner: owner, repo: repo)
        if let cached {
            request.setValue(cached.etag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await URLSession.shared.data(for: request, delegate: MihomoDownloadProgressDelegate { _ in })

        guard let httpResponse = response as? HTTPURLResponse else {
            throw MihomoDownloadError.networkError(L10n.string("无效的响应"))
        }

        if httpResponse.statusCode == 304, let cached {
            AppLogger.debug("GitHub API 返回 304 Not Modified，使用缓存的 Release 列表")
            guard let prerelease = cached.releases.first(where: { $0.prerelease }) else {
                throw MihomoDownloadError.noPrerelease
            }
            return prerelease
        }

        guard httpResponse.statusCode == 200 else {
            throw Self.releasesAPIError(response: httpResponse, data: data)
        }

        let releases = try JSONDecoder().decode([GitHubRelease].self, from: data)
        if let etag = httpResponse.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !etag.isEmpty {
            releaseCache.store(etag: etag, releases: releases, owner: owner, repo: repo)
        }

        // 查找最新的预发布版本
        guard let prerelease = releases.first(where: { $0.prerelease }) else {
            throw MihomoDownloadError.noPrerelease
        }

        return prerelease
    }

    static func releasesAPIError(response: HTTPURLResponse, data: Data, now: Date = Date()) -> MihomoDownloadError {
        let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let rawMessage = (try? JSONDecoder().decode(GitHubAPIErrorBody.self, from: data))?.message?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let message: String? = rawMessage.flatMap { value in
            guard !value.isEmpty else { return nil }
            return value.count > 160 ? String(value.prefix(160)) : value
        }

        AppLogger.warning(
            "GitHub Releases API 请求失败: status=\(response.statusCode), remaining=\(remaining ?? "nil"), reset=\(reset ?? "nil"), retryAfter=\(retryAfter ?? "nil"), message=\(message ?? "nil")"
        )

        if response.statusCode == 403 || response.statusCode == 429 {
            if remaining == "0" {
                if let reset, let timestamp = TimeInterval(reset), timestamp.isFinite, timestamp > 0 {
                    let resetDate = Date(timeIntervalSince1970: timestamp)
                    if resetDate > now {
                        return .networkError(L10n.format(
                            "GitHub API 请求频率受限，请在 %@ 后重试或切换网络节点",
                            resetDate.formatted(date: .abbreviated, time: .standard)
                        ))
                    }
                }
                return .networkError(L10n.string("GitHub API 请求频率受限，请稍后重试或切换网络节点"))
            }

            let isRateLimited = response.statusCode == 429
                || (retryAfter.map { !$0.isEmpty } ?? false)
                || (message?.localizedCaseInsensitiveContains("rate limit") ?? false)
            if isRateLimited {
                if let retryAfter, let retryDate = parseRetryAfterDate(retryAfter, from: now), retryDate > now {
                    return .networkError(L10n.format(
                        "GitHub API 请求频率受限，请在 %@ 后重试或切换网络节点",
                        retryDate.formatted(date: .abbreviated, time: .standard)
                    ))
                }
                return .networkError(L10n.string("GitHub API 请求频率受限，请稍后重试或切换网络节点"))
            }

            if response.statusCode == 403, let message {
                return .networkError("HTTP 403 (\(message))")
            }
        }

        return .networkError("HTTP \(response.statusCode)")
    }

    private static func parseRetryAfterDate(_ value: String, from currentDate: Date) -> Date? {
        if !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
           let seconds = TimeInterval(value), seconds.isFinite {
            return currentDate.addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: value)
    }

    /// 查找匹配的 asset
    private func findMatchingAsset(release: GitHubRelease, filenameTemplate: String) -> GitHubAsset? {
        // 查找以模板开头且以 .gz 结尾的文件
        return release.assets.first { asset in
            asset.name.hasPrefix(filenameTemplate) && asset.name.hasSuffix(".gz")
                && !asset.name.contains("/") && !asset.name.contains("..")
        }
    }

    private func downloadAsset(asset: GitHubAsset, to destination: URL, progressHandler: ProgressHandler?) async throws {
        guard let url = URL(string: asset.browserDownloadUrl), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else {
            throw MihomoDownloadError.invalidDownloadURL(asset.browserDownloadUrl)
        }

        AppLogger.debug("开始下载: \(url.absoluteString)")
        AppLogger.debug("目标路径: \(destination.path)")

        var lastError: Error?

        for attempt in 1...maxRetryCount {
            do {
                try Task.checkCancellation()
                if attempt > 1 {
                    AppLogger.info("第 \(attempt) 次重试下载...")
                    try await Task.sleep(nanoseconds: retryDelay)
                }

                try await performDownload(
                    url: url,
                    destinationPath: destination,
                    progressHandler: progressHandler
                )
                return
            } catch {
                try Task.checkCancellation()
                lastError = error
                let errorMessage = (error as NSError).localizedDescription

                // 检查是否是可重试的网络错误
                if isRetryableError(error) {
                    AppLogger.warning("下载失败 (尝试 \(attempt)/\(maxRetryCount)): \(errorMessage)")
                    if attempt < maxRetryCount {
                        continue
                    }
                } else {
                    // 不可重试的错误，直接抛出
                    throw error
                }
            }
        }

        // 所有重试都失败
        throw MihomoDownloadError.downloadFailed(L10n.format(
            "网络连接失败，已重试 %lld 次: %@",
            maxRetryCount,
            lastError?.localizedDescription ?? L10n.string("未知错误")
        ))
    }

    /// 判断错误是否可以重试
    private func isRetryableError(_ error: Error) -> Bool {
        let nsError = error as NSError

        // URLError 的可重试错误码
        let retryableURLErrorCodes: Set<Int> = [
            NSURLErrorNetworkConnectionLost,        // -1005: 网络连接丢失
            NSURLErrorNotConnectedToInternet,       // -1009: 未连接到互联网
            NSURLErrorTimedOut,                     // -1001: 请求超时
            NSURLErrorCannotConnectToHost,          // -1004: 无法连接到主机
            NSURLErrorCannotFindHost,               // -1003: 找不到主机
            NSURLErrorDNSLookupFailed,              // -1006: DNS 查找失败
            NSURLErrorSecureConnectionFailed,       // -1200: 安全连接失败
        ]

        return nsError.domain == NSURLErrorDomain && retryableURLErrorCodes.contains(nsError.code)
    }

    /// 执行实际的下载操作
    private func performDownload(
        url: URL,
        destinationPath: URL,
        progressHandler: ProgressHandler?
    ) async throws {
        // 使用针对大文件优化的配置
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
            "Accept": "*/*"
        ]
        
        // 增加并发连接数以提升速度（虽然单个下载可能效果有限，但有助于绕过限制）
        config.httpMaximumConnectionsPerHost = 8
        
        let progressDelegate = MihomoDownloadProgressDelegate { progress in
            progressHandler?(progress)
        }
        let session = URLSession(configuration: config)
        defer {
            progressDelegate.finish()
            session.finishTasksAndInvalidate()
        }
        // Each retry gets a new delegate and starts without assuming the server's content length.
        progressDelegate.start()
        let (tempURL, response) = try await session.download(from: url, delegate: progressDelegate)

        do {
            try Task.checkCancellation()
            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                throw MihomoDownloadError.downloadFailed(L10n.format(
                    "HTTP 请求失败，状态码: %lld",
                    (response as? HTTPURLResponse)?.statusCode ?? -1
                ))
            }
            try FileManager.default.moveItem(at: tempURL, to: destinationPath)
        } catch {
            do {
                try FileManager.default.removeItem(at: tempURL)
            } catch let removeError as NSError
                where removeError.domain == NSCocoaErrorDomain && removeError.code == NSFileNoSuchFileError {
                // Already removed by URLSession or never materialized.
            } catch {
                AppLogger.warning("清理临时下载文件失败: \(error.localizedDescription)")
            }
            throw error
        }

        progressDelegate.complete()
        AppLogger.debug("下载并移动完成: \(destinationPath.lastPathComponent)")

    }

    private func verifyAssetDigest(at url: URL, expectedDigest: String?) throws {
        guard let expectedDigest, !expectedDigest.isEmpty else {
            throw MihomoDownloadError.integrityCheckFailed(
                L10n.string("GitHub asset 未提供 SHA-256 digest")
            )
        }

        let components = expectedDigest.split(separator: ":", maxSplits: 1).map(String.init)
        guard components.count == 2, components[0].lowercased() == "sha256" else {
            throw MihomoDownloadError.integrityCheckFailed(
                L10n.format("不支持的 digest 格式：%@", expectedDigest)
            )
        }

        let input = try FileHandle(forReadingFrom: url)
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        try input.close()
        let actualDigest = hash.finalize()
            .map { String(format: "%02x", $0) }
            .joined()

        guard actualDigest == components[1].lowercased() else {
            throw MihomoDownloadError.integrityCheckFailed(
                L10n.string("下载文件的 SHA-256 与 GitHub Release 不一致")
            )
        }
        AppLogger.info("GitHub asset SHA-256 校验通过")
    }

    /// Decompresses and validates the complete gzip archive using system zlib.
    private func decompressGzip(at source: URL, to destination: URL) throws {
        do {
            try GzipDecompressor.decompress(at: source, to: destination)
        } catch GzipDecompressor.DecompressionError.invalidArchive {
            throw MihomoDownloadError.decompressionFailed
        } catch GzipDecompressor.DecompressionError.outputTooLarge {
            throw MihomoDownloadError.decompressedKernelTooLarge
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
    }

    /// 格式化文件大小
    ///
    /// 使用 macOS 12+ 的 `.formatted(.byteCount())` API
    private func formatFileSize(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file))
    }
}

extension MihomoDownloadProgressDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
}

// MARK: - Download Errors

/// Mihomo 下载错误
nonisolated enum MihomoDownloadError: LocalizedError {
    case emptyFilenameTemplate
    case decompressedKernelTooLarge
    case invalidGitHubURL(String)
    case networkError(String)
    case noPrerelease
    case assetNotFound(String)
    case invalidDownloadURL(String)
    case downloadFailed(String)
    case decompressionFailed
    case integrityCheckFailed(String)
    case fileOperationFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyFilenameTemplate:
            return L10n.string("内核文件名模板不能为空")
        case .decompressedKernelTooLarge:
            return L10n.string("解压后的内核超过 256 MiB 限制")
        case .invalidGitHubURL(let url):
            return L10n.format("无效的 GitHub URL: %@", url)
        case .networkError(let reason):
            return L10n.format("网络错误: %@", reason)
        case .noPrerelease:
            return L10n.string("未找到预发布版本")
        case .assetNotFound(let template):
            return L10n.format("未找到匹配的文件: %@", template)
        case .invalidDownloadURL(let url):
            return L10n.format("无效的下载地址: %@", url)
        case .downloadFailed(let reason):
            return L10n.format("下载失败: %@", reason)
        case .decompressionFailed:
            return L10n.string("解压失败")
        case .integrityCheckFailed(let reason):
            return L10n.format("完整性校验失败: %@", reason)
        case .fileOperationFailed(let reason):
            return L10n.format("文件操作失败: %@", reason)
        }
    }
}
