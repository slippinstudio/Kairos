//
//  AppLogger.swift
//  Inlet
//
//  Created by SlippinDylan on 2025/12/31.
//

import Foundation

/// 全局日志单例
///
/// 提供统一的日志接口，支持：
/// - 6个日志级别（trace/debug/info/warning/error/critical）
/// - 自动捕获调用位置（文件名、函数名、行号）
/// - 线程安全的异步写入
/// - 日志级别过滤
/// - 多后端输出（LogStore + Console）
///
/// 使用示例：
/// ```swift
/// AppLogger.info("用户点击了开始检测按钮")
/// AppLogger.error("网络请求失败", error: someError)
/// AppLogger.debug("当前状态", data: ["ip": ipAddress, "status": status])
/// ```
@globalActor
actor AppLogger {
    // MARK: - Singleton

    static let shared = AppLogger()

    // MARK: - Properties

    /// 最低日志级别（低于此级别的日志将被忽略）
    private var minimumLevel: LogLevel

    /// 串行队列（确保日志按顺序写入）
    private let loggingQueue = DispatchQueue(
        label: "studio.slippindylan.inlet.logging",
        qos: .utility
    )

    // MARK: - Initializer

    private init() {
        minimumLevel = LogPreferences.minimumLevel()
    }

    // MARK: - Configuration

    /// 设置最低日志级别
    ///
    /// - Parameter level: 最低日志级别
    ///
    /// 低于此级别的日志将被忽略。例如，设置为 `.info` 后，
    /// `.trace` 和 `.debug` 级别的日志将不会被记录。
    func setMinimumLevel(_ level: LogLevel) {
        minimumLevel = level
    }

    private static let querySecretRegex = try! Regex(#"(?i)([?&](?:key|token|api_key|apikey|access_token)=)[^&\s"'<>]+"#)
    private static let dbipPathSecretRegex = try! Regex(#"(?i)(https://api\.db-ip\.com/v2/)(?!free/)[^/\s"'<>]+"#)

    private nonisolated static func redactSecrets(in text: String) -> String {
        var sanitized = text.replacing(querySecretRegex) { match in
            "\(match.output[1].substring ?? "")REDACTED"
        }
        sanitized = sanitized.replacing(dbipPathSecretRegex) { match in
            "\(match.output[1].substring ?? "")REDACTED"
        }
        return sanitized
    }

    // MARK: - Logging Methods

    /// 记录 TRACE 级别日志
    ///
    /// - Parameters:
    ///   - message: 日志消息
    ///   - file: 源文件路径（自动捕获）
    ///   - function: 函数名（自动捕获）
    ///   - line: 行号（自动捕获）
    static func trace(
        _ message: String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        let timestamp = Date()
        Task {
            await shared.log(
                timestamp: timestamp,
                level: .trace,
                message: message,
                file: file,
                function: function,
                line: line
            )
        }
    }

    /// 记录 DEBUG 级别日志
    ///
    /// - Parameters:
    ///   - message: 日志消息
    ///   - file: 源文件路径（自动捕获）
    ///   - function: 函数名（自动捕获）
    ///   - line: 行号（自动捕获）
    static func debug(
        _ message: String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        let timestamp = Date()
        Task {
            await shared.log(
                timestamp: timestamp,
                level: .debug,
                message: message,
                file: file,
                function: function,
                line: line
            )
        }
    }

    /// 记录 INFO 级别日志
    ///
    /// - Parameters:
    ///   - message: 日志消息
    ///   - file: 源文件路径（自动捕获）
    ///   - function: 函数名（自动捕获）
    ///   - line: 行号（自动捕获）
    static func info(
        _ message: String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        let timestamp = Date()
        Task {
            await shared.log(
                timestamp: timestamp,
                level: .info,
                message: message,
                file: file,
                function: function,
                line: line
            )
        }
    }

    /// 记录 WARNING 级别日志
    ///
    /// - Parameters:
    ///   - message: 日志消息
    ///   - file: 源文件路径（自动捕获）
    ///   - function: 函数名（自动捕获）
    ///   - line: 行号（自动捕获）
    static func warning(
        _ message: String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        let timestamp = Date()
        Task {
            await shared.log(
                timestamp: timestamp,
                level: .warning,
                message: message,
                file: file,
                function: function,
                line: line
            )
        }
    }

    /// 记录 ERROR 级别日志
    ///
    /// - Parameters:
    ///   - message: 日志消息
    ///   - error: 错误对象（可选）
    ///   - file: 源文件路径（自动捕获）
    ///   - function: 函数名（自动捕获）
    ///   - line: 行号（自动捕获）
    static func error(
        _ message: String,
        error: Error? = nil,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        let timestamp = Date()
        let errorDescription = error?.localizedDescription
        Task {
            let fullMessage = if let errorDescription {
                "\(message) - Error: \(errorDescription)"
            } else {
                message
            }

            await shared.log(
                timestamp: timestamp,
                level: .error,
                message: fullMessage,
                file: file,
                function: function,
                line: line
            )
        }
    }

    /// 记录 CRITICAL 级别日志
    ///
    /// - Parameters:
    ///   - message: 日志消息
    ///   - error: 错误对象（可选）
    ///   - file: 源文件路径（自动捕获）
    ///   - function: 函数名（自动捕获）
    ///   - line: 行号（自动捕获）
    static func critical(
        _ message: String,
        error: Error? = nil,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        let timestamp = Date()
        let errorDescription = error?.localizedDescription
        Task {
            let fullMessage = if let errorDescription {
                "\(message) - Error: \(errorDescription)"
            } else {
                message
            }

            await shared.log(
                timestamp: timestamp,
                level: .critical,
                message: fullMessage,
                file: file,
                function: function,
                line: line
            )
        }
    }

    // MARK: - Internal Logging

    /// 内部日志记录方法
    ///
    /// - Parameters:
    ///   - timestamp: 同步捕获的时间戳
    ///   - level: 日志级别
    ///   - message: 日志消息
    ///   - file: 源文件路径
    ///   - function: 函数名
    ///   - line: 行号
    private func log(
        timestamp: Date,
        level: LogLevel,
        message: String,
        file: String,
        function: String,
        line: Int
    ) {
        // 级别过滤
        guard level >= minimumLevel else {
            return
        }

        // 创建日志条目
        let entry = LogEntry(
            timestamp: timestamp,
            level: level,
            message: Self.redactSecrets(in: message),
            file: file,
            function: function,
            line: line
        )

        // 异步写入日志存储（避免阻塞主线程）
        loggingQueue.async {
            Task { @MainActor in
                LogStore.shared.append(entry)
            }
        }

        // 同时输出到 Xcode Console（开发时方便调试）
        #if DEBUG
        // 在后台队列格式化字符串，避免在 actor 上下文中访问 NSColor
        loggingQueue.async {
            Task { @MainActor in
                print(entry.formattedString)
            }
        }
        #endif
    }
}
