//
//  IPQueryViewModel.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/30.
//

import Foundation
import Observation

@MainActor
@Observable
final class IPQueryViewModel {
    static let shared = IPQueryViewModel()

    var result: IPQueryResult?
    var isLoading = false
    var errorMessage: String?

    /// IP 地址输入（持久化存储，切换 Tab 后保留）
    var ipAddress: String = ""

    @ObservationIgnored private var queryTask: Task<Void, Never>?
    @ObservationIgnored private var queryID: UUID?
    private let service = IPQueryService()

    private init() {}

    /// 查询IP信息
    /// - Parameter ip: IP地址
    func queryIP(_ ip: String) async {
        queryTask?.cancel()
        let trimmedIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIP.isEmpty else {
            reset()
            return
        }

        AppLogger.debug("开始查询IP信息: \(trimmedIP)")
        let id = UUID()
        queryID = id
        isLoading = true
        errorMessage = nil
        result = nil

        let task = Task {
            defer {
                if queryID == id {
                    queryTask = nil
                    queryID = nil
                    isLoading = false
                }
            }

            do {
                try Task.checkCancellation()
                let queryResult = try await service.fetchIPInfo(ip: trimmedIP)
                guard queryID == id, !Task.isCancelled else { return }
                result = queryResult
                AppLogger.info("IP查询成功: \(trimmedIP)")
            } catch {
                guard queryID == id, !Task.isCancelled, !(error is CancellationError),
                      (error as? URLError)?.code != .cancelled else { return }
                if let queryError = error as? IPQueryError {
                    errorMessage = queryError.errorDescription
                } else {
                    errorMessage = L10n.format("查询失败: %@", error.localizedDescription)
                }
                AppLogger.error("IP查询失败: \(trimmedIP), 错误: \(error.localizedDescription)")
            }
        }
        queryTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// 重置状态
    func reset() {
        AppLogger.debug("重置IP查询状态")
        queryTask?.cancel()
        queryTask = nil
        queryID = nil
        result = nil
        errorMessage = nil
        isLoading = false
    }
}
