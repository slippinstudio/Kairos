import Foundation

enum AppLogger {
    nonisolated static func debug(_ message: String) {}
    nonisolated static func info(_ message: String) {}
    nonisolated static func warning(_ message: String) {}
    nonisolated static func error(_ message: String) {}
}

private nonisolated final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double?] = []

    func record(_ progress: Double?) { lock.withLock { values.append(progress) } }
    var snapshot: [Double?] { lock.withLock { values } }
}

@main
struct MihomoDownloadProgressTests {
    static func main() throws {
        for releaseName in ["null", "\"Named release\""] {
            let json = "[{\"tag_name\":\"v0.9.0\",\"name\":\(releaseName),\"prerelease\":true,\"assets\":[]}]"
            let releases = try JSONDecoder().decode([MihomoDownloadService.GitHubRelease].self, from: Data(json.utf8))
            precondition(releases.count == 1 && releases[0].tagName == "v0.9.0",
                "Optional, unused release titles cannot block valid GitHub releases")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let url = URL(string: "https://fixture.invalid/kernel.gz") else { fatalError("Invalid fixture URL") }
        // The task remains suspended; only native delegate events are injected below.
        let task = session.downloadTask(with: url)

        let recorder = ProgressRecorder()
        let delegate = MihomoDownloadProgressDelegate { recorder.record($0) }
        delegate.start()
        delegate.urlSession(session, downloadTask: task, didWriteData: 25, totalBytesWritten: 25, totalBytesExpectedToWrite: 100)
        delegate.urlSession(session, downloadTask: task, didWriteData: 25, totalBytesWritten: 50, totalBytesExpectedToWrite: 100)
        delegate.urlSession(session, downloadTask: task, didWriteData: 10, totalBytesWritten: 60, totalBytesExpectedToWrite: NSURLSessionTransferSizeUnknown)
        delegate.urlSession(session, downloadTask: task, didWriteData: 10, totalBytesWritten: 70, totalBytesExpectedToWrite: 0)
        delegate.complete()
        delegate.urlSession(session, downloadTask: task, didWriteData: 5, totalBytesWritten: 75, totalBytesExpectedToWrite: 100)
        delegate.complete()
        precondition(recorder.snapshot == [nil, 0.25, 0.5, nil, nil, 1], "Use cumulative bytes; unknown size stays indeterminate, and completion closes progress")

        let retryRecorder = ProgressRecorder()
        let firstAttempt = MihomoDownloadProgressDelegate { retryRecorder.record($0) }
        firstAttempt.start()
        firstAttempt.urlSession(session, downloadTask: task, didWriteData: 80, totalBytesWritten: 80, totalBytesExpectedToWrite: 100)
        firstAttempt.finish()
        let retry = MihomoDownloadProgressDelegate { retryRecorder.record($0) }
        retry.start()
        firstAttempt.urlSession(session, downloadTask: task, didWriteData: 10, totalBytesWritten: 90, totalBytesExpectedToWrite: 100)
        retry.urlSession(session, downloadTask: task, didWriteData: 20, totalBytesWritten: 20, totalBytesExpectedToWrite: 100)
        retry.finish()
        precondition(retryRecorder.snapshot == [nil, 0.8, nil, 0.2], "A retry resets progress and cannot receive late events from the failed attempt")

        let concurrentRecorder = ProgressRecorder()
        let concurrent = MihomoDownloadProgressDelegate { concurrentRecorder.record($0) }
        concurrent.start()
        let workers = DispatchGroup()
        for _ in 0..<8 {
            workers.enter()
            DispatchQueue.global().async {
                for written in 1...200 {
                    concurrent.urlSession(session, downloadTask: task, didWriteData: 1, totalBytesWritten: Int64(written), totalBytesExpectedToWrite: 200)
                }
                workers.leave()
            }
        }
        concurrent.finish()
        let countAfterFinish = concurrentRecorder.snapshot.count
        workers.wait()
        precondition(concurrentRecorder.snapshot.count == countAfterFinish, "Closing drains in-flight delivery and excludes subsequent callbacks")

        // Release API error classification & diagnostics
        let fixtureURL = URL(string: "https://api.github.com/repos/vernesong/mihomo/releases")!
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

        func makeResponse(status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: fixtureURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }

        let resetTime = fixedNow.addingTimeInterval(3600)
        let resetString = String(Int(resetTime.timeIntervalSince1970))
        let primaryLimitError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": resetString]),
            data: Data(),
            now: fixedNow
        )
        let expectedResetText = resetTime.formatted(date: .abbreviated, time: .standard)
        precondition(
            primaryLimitError.localizedDescription.contains("GitHub API 请求频率受限")
                && primaryLimitError.localizedDescription.contains(expectedResetText),
            "403 with X-RateLimit-Remaining=0 and X-RateLimit-Reset must report formatted reset time"
        )

        let pastResetString = String(Int(fixedNow.addingTimeInterval(-60).timeIntervalSince1970))
        let pastResetError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": pastResetString]),
            data: Data(),
            now: fixedNow
        )
        precondition(
            pastResetError.localizedDescription.contains("GitHub API 请求频率受限，请稍后重试或切换网络节点"),
            "Past X-RateLimit-Reset must fall back to generic rate-limit guidance"
        )

        let primaryLimitNoResetError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 403, headers: ["X-RateLimit-Remaining": "0"]),
            data: Data(),
            now: fixedNow
        )
        precondition(
            primaryLimitNoResetError.localizedDescription.contains("GitHub API 请求频率受限，请稍后重试或切换网络节点"),
            "403 with X-RateLimit-Remaining=0 without reset must report generic rate-limit guidance"
        )

        let retryAfterTime = fixedNow.addingTimeInterval(120)
        let retryAfterError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 403, headers: ["Retry-After": "120"]),
            data: Data(),
            now: fixedNow
        )
        let expectedRetryText = retryAfterTime.formatted(date: .abbreviated, time: .standard)
        precondition(
            retryAfterError.localizedDescription.contains("GitHub API 请求频率受限")
                && retryAfterError.localizedDescription.contains(expectedRetryText),
            "403 with Retry-After seconds must report retry time"
        )

        let zeroRetryAfterError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 403, headers: ["Retry-After": "0"]),
            data: Data(),
            now: fixedNow
        )
        precondition(
            zeroRetryAfterError.localizedDescription.contains("GitHub API 请求频率受限，请稍后重试或切换网络节点"),
            "Retry-After: 0 must fall back to generic rate-limit guidance"
        )

        let httpDateFormatter = DateFormatter()
        httpDateFormatter.locale = Locale(identifier: "en_US_POSIX")
        httpDateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        httpDateFormatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let httpDateTarget = fixedNow.addingTimeInterval(300)
        let httpDateRetryError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 429, headers: ["Retry-After": httpDateFormatter.string(from: httpDateTarget)]),
            data: Data(),
            now: fixedNow
        )
        let expectedHTTPDateText = httpDateTarget.formatted(date: .abbreviated, time: .standard)
        precondition(
            httpDateRetryError.localizedDescription.contains("GitHub API 请求频率受限")
                && httpDateRetryError.localizedDescription.contains(expectedHTTPDateText),
            "429 with HTTP-date Retry-After must report retry time"
        )

        let bareTooManyRequestsError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 429),
            data: Data(),
            now: fixedNow
        )
        precondition(
            bareTooManyRequestsError.localizedDescription.contains("GitHub API 请求频率受限，请稍后重试或切换网络节点"),
            "Bare HTTP 429 without headers or message must report rate-limit guidance"
        )

        let messageRateLimitError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 403),
            data: Data("{\"message\":\"API rate limit exceeded for 1.2.3.4\"}".utf8),
            now: fixedNow
        )
        precondition(
            messageRateLimitError.localizedDescription.contains("GitHub API 请求频率受限，请稍后重试或切换网络节点"),
            "403 with rate limit JSON message must report rate-limit guidance"
        )

        let proxyForbiddenError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 403),
            data: Data("{\"message\":\"Forbidden by proxy\"}".utf8),
            now: fixedNow
        )
        precondition(
            proxyForbiddenError.localizedDescription.contains("HTTP 403 (Forbidden by proxy)"),
            "Other 403 errors with JSON message must preserve the message"
        )

        let serverError = MihomoDownloadService.releasesAPIError(
            response: makeResponse(status: 500),
            data: Data(),
            now: fixedNow
        )
        precondition(
            serverError.localizedDescription.contains("HTTP 500"),
            "Non-403/429 errors must report HTTP status code"
        )

        // ReleaseCache behavior
        let cache = MihomoDownloadService.ReleaseCache()
        precondition(cache.entry(owner: "vernesong", repo: "mihomo") == nil, "Cache miss returns nil")
        let releaseV1 = MihomoDownloadService.GitHubRelease(tagName: "v1", prerelease: true, assets: [])
        let releaseV2 = MihomoDownloadService.GitHubRelease(tagName: "v2", prerelease: true, assets: [])
        cache.store(etag: "W/\"etag-1\"", releases: [releaseV1], owner: "Vernesong", repo: "Mihomo")
        let hit1 = cache.entry(owner: "vernesong", repo: "mihomo")
        precondition(hit1?.etag == "W/\"etag-1\"" && hit1?.releases.first?.tagName == "v1", "Cache hit is case-insensitive")
        cache.store(etag: "W/\"etag-2\"", releases: [releaseV2], owner: "vernesong", repo: "mihomo")
        let hit2 = cache.entry(owner: "VERNESONG", repo: "MIHOMO")
        precondition(hit2?.etag == "W/\"etag-2\"" && hit2?.releases.first?.tagName == "v2", "Cache store overwrites prior entry")

        print("Mihomo download progress, unknown lengths, retry reset, late callback, 403 diagnostics and ETag cache checks passed (no downloads)")
    }
}
