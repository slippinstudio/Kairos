//
//  LogStore.swift
//  Inlet
//
//  Created by SlippinDylan on 2025/12/31.
//

import Foundation
import SwiftUI
import Observation

/// 日志存储管理器
///
/// 负责：
/// - 存储所有日志条目（内存+文件）
/// - 提供线程安全的读写接口
/// - 实现循环缓冲区（限制最大10,000条）
/// - 批量更新UI（优化性能）
/// - 持久化到文件（防止崩溃日志丢失）
/// - 导出到文件
@MainActor
@Observable
final class LogStore {
    // MARK: - Singleton

    static let shared = LogStore()

    // MARK: - Published Properties

    /// 所有日志条目（发布属性，用于 SwiftUI 绑定）
    private(set) var entries: [LogEntry] = []

    // MARK: - Private Properties

    /// 最大日志条目数（循环缓冲区）
    private let maxEntries: Int = 10_000

    /// 单个日志文件大小上限（10MB）
    private let maxLogFileSize = 10 * 1024 * 1024

    /// 日志保留天数
    private let logRetentionDays = 7

    /// 默认日志保留天数
    private nonisolated static let defaultLogRetentionDays = 7

    /// 批量更新缓冲区
    private var pendingEntries: [LogEntry] = []

    /// 批量更新定时器任务（不参与观察，以便 deinit 访问）
    @ObservationIgnored
    private var batchUpdateTask: Task<Void, Never>?

    /// 批量更新间隔（秒）
    private let batchUpdateInterval: TimeInterval = 0.5

    /// 批量更新阈值（条目数）
    private let batchUpdateThreshold: Int = 10

    /// 日志目录
    private let logsDir: URL

    /// 当前日志文件对应的日期字符串
    private var currentDateString: String

    /// 是否已永久关闭（退出阶段阻止延迟异步日志任务重新写入）
    private var isClosed = false

    /// 日志文件路径
    private(set) var logFileURL: URL

    /// 文件写入队列（串行，确保写入顺序）
    private let fileQueue = DispatchQueue(
        label: "studio.slippindylan.inlet.logging.file",
        qos: .utility
    )

    /// 文件写入器（线程安全封装）
    private let fileWriter: LogFileWriter

    // MARK: - Initializer

    private init() {
        // 确定日志文件路径
        let logsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inlet/Logs", isDirectory: true)
        self.logsDir = logsDir

        // 创建并收紧日志目录权限
        Self.ensureSecureLogDirectory(at: logsDir)
        Self.cleanupExpiredLogFiles(in: logsDir)

        // 日志文件名包含日期（使用 ISO 8601 日期格式）
        let dateString = Self.dateString(for: Date())
        self.currentDateString = dateString
        let initialLogURL = logsDir.appendingPathComponent("inlet-\(dateString).log")
        logFileURL = initialLogURL

        // 初始化文件写入器
        fileWriter = LogFileWriter(
            fileURL: initialLogURL,
            queue: fileQueue,
            maxFileSize: maxLogFileSize
        )

        // 私有初始化器，确保单例模式
        setupBatchUpdateTimer()
    }

    // MARK: - Public Methods

    /// 添加日志条目
    ///
    /// - Parameter entry: 日志条目
    ///
    /// ## 实现说明
    /// 1. 立即写入文件（防止崩溃丢失）
    /// 2. 加入内存缓冲区（批量更新UI）
    ///
    /// ## 性能优化
    /// - 文件写入在后台队列异步执行
    /// - UI更新使用批量机制（0.5秒或10条）
    func append(_ entry: LogEntry) {
        guard !isClosed else { return }

        let entryDate = Self.dateString(for: entry.timestamp)
        if entryDate != currentDateString {
            currentDateString = entryDate
            let nextURL = logsDir.appendingPathComponent("inlet-\(entryDate).log")
            logFileURL = nextURL
            fileWriter.switchFile(to: nextURL)
            let directory = logsDir
            fileQueue.async {
                Self.ensureSecureLogDirectory(at: directory)
                Self.cleanupExpiredLogFiles(in: directory)
            }
        }

        // ✅ 立即写入文件（防止崩溃丢失）
        writeToFile(entry)

        // 加入内存缓冲区
        pendingEntries.append(entry)

        // 如果缓冲区达到阈值，立即触发批量更新
        if pendingEntries.count >= batchUpdateThreshold {
            flushPendingEntries()
        }
    }

    func close(finalEntry: LogEntry? = nil) {
        guard !isClosed else { return }
        if let finalEntry {
            append(finalEntry)
        }
        isClosed = true
        batchUpdateTask?.cancel()
        batchUpdateTask = nil
        flushPendingEntries()
        fileWriter.close(permanently: true)
    }

    /// 清空所有日志
    func clear() {
        entries.removeAll()
        pendingEntries.removeAll()
    }

    /// 导出日志到文件
    ///
    /// - Parameter url: 导出文件路径
    /// - Throws: 文件写入错误
    func exportToFile(url: URL) throws {
        // 先刷新待处理条目
        flushPendingEntries()

        let content = entries.map { $0.plainTextString }.joined(separator: "\n")
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Private Methods - File Operations

    /// 写入日志到文件
    ///
    /// - Parameter entry: 日志条目
    ///
    /// ## 实现说明
    /// - 在后台队列异步执行
    /// - 使用 FileHandle 追加写入（性能优于重写整个文件）
    /// - 每条日志立即写入，确保崩溃时不丢失
    private func writeToFile(_ entry: LogEntry) {
        let logLine = entry.plainTextString + "\n"
        let shouldSync = entry.level >= .error
        fileWriter.write(logLine, synchronize: shouldSync)
    }

    private nonisolated static func dateString(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private nonisolated static func isSymlink(at url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private nonisolated static func ensureSecureLogDirectory(at directory: URL) {
        guard !isSymlink(at: directory) else { return }
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard !isSymlink(at: directory) else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private nonisolated static func cleanupExpiredLogFiles(in directory: URL) {
        guard !isSymlink(at: directory) else { return }
        let cutoffDate = Calendar.current.date(
            byAdding: .day,
            value: -defaultLogRetentionDays,
            to: Date()
        ) ?? .distantPast
        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for fileURL in fileURLs where fileURL.pathExtension == "log" && !isSymlink(at: fileURL) {
            let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
            let modifiedAt = values?.contentModificationDate ?? .distantPast
            if modifiedAt < cutoffDate {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    /// 设置批量更新定时任务
    private func setupBatchUpdateTimer() {
        batchUpdateTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(0.5))
                guard !Task.isCancelled else { break }
                self?.flushPendingEntries()
            }
        }
    }

    /// 刷新待处理的日志条目（批量更新）
    private func flushPendingEntries() {
        guard !pendingEntries.isEmpty else {
            return
        }

        // 将待处理的条目添加到主存储
        entries.append(contentsOf: pendingEntries)

        // 实现循环缓冲区：如果超过最大容量，删除最旧的条目
        if entries.count > maxEntries {
            let excessCount = entries.count - maxEntries
            entries.removeFirst(excessCount)
        }

        // 清空缓冲区
        pendingEntries.removeAll()
    }

    // MARK: - Deinitializer

    deinit {
        // 取消批量更新任务
        batchUpdateTask?.cancel()

        // 关闭文件写入器（确保数据完整写入）
        fileWriter.close()
    }
}

// MARK: - Helper Extensions

extension LogStore {
    /// 获取统计信息
    var statistics: LogStatistics {
        let counts = Dictionary(grouping: entries, by: { $0.level })
            .mapValues { $0.count }

        return LogStatistics(
            total: entries.count,
            trace: counts[.trace] ?? 0,
            debug: counts[.debug] ?? 0,
            info: counts[.info] ?? 0,
            warning: counts[.warning] ?? 0,
            error: counts[.error] ?? 0,
            critical: counts[.critical] ?? 0
        )
    }
}

// MARK: - Statistics Model

/// 日志统计信息
struct LogStatistics {
    let total: Int
    let trace: Int
    let debug: Int
    let info: Int
    let warning: Int
    let error: Int
    let critical: Int
}

// MARK: - Log File Writer

/// 线程安全的日志文件写入器
///
/// 此类独立于 MainActor，解决 Swift 6 的并发隔离问题。
/// 所有文件操作都在指定的串行队列上执行。
final class LogFileWriter: @unchecked Sendable {
    private var fileURL: URL
    private let queue: DispatchQueue
    private let maxFileSize: Int
    private var fileHandle: FileHandle?
    private var isPermanentlyClosed = false

    init(fileURL: URL, queue: DispatchQueue, maxFileSize: Int) {
        self.fileURL = fileURL
        self.queue = queue
        self.maxFileSize = maxFileSize
    }

    func switchFile(to newURL: URL) {
        queue.async { [weak self] in
            guard let self, !self.isPermanentlyClosed else { return }
            if let handle = self.fileHandle {
                self.fileHandle = nil
                try? handle.synchronize()
                try? handle.close()
            }
            self.fileURL = newURL
        }
    }

    private static func isSymlink(at url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private func openForAppend() throws -> FileHandle {
        if let fileHandle { return fileHandle }
        let directory = fileURL.deletingLastPathComponent()
        guard !Self.isSymlink(at: directory), !Self.isSymlink(at: fileURL) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let fd = Darwin.open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
        }
        // Apply 0600 on the already-opened descriptor so umask never weakens or follows symlinks.
        _ = fchmod(fd, 0o600)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.seekToEnd()
        fileHandle = handle
        return handle
    }

    /// 写入日志行
    /// - Parameters:
    ///   - logLine: 日志内容
    ///   - synchronize: 是否立即同步到磁盘
    func write(_ logLine: String, synchronize: Bool) {
        queue.async { [weak self] in
            guard let self, !self.isPermanentlyClosed else { return }

            do {
                let data = Data(logLine.utf8)
                let handle = try self.openForAppend()
                let size = try handle.offset()
                if size + UInt64(data.count) > UInt64(self.maxFileSize) {
                    try self.rotate(handle: handle, size: size, appending: data)
                } else {
                    try handle.write(contentsOf: data)
                }
                if synchronize {
                    try self.openForAppend().synchronize()
                }
            } catch {
                print("❌ 日志文件写入失败: \(error.localizedDescription)")
            }
        }
    }

    private func rotate(handle: FileHandle, size: UInt64, appending data: Data) throws {
        guard !Self.isSymlink(at: fileURL) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let target = maxFileSize / 2
        var payload = Data()
        if data.count < target {
            // Read one preceding byte to keep a line that starts exactly at the cutoff.
            let tailLength = UInt64(target - data.count + 1)
            let reader = try FileHandle(forReadingFrom: fileURL)
            try reader.seek(toOffset: size - tailLength)
            let tail = try reader.readToEnd() ?? Data()
            try reader.close()
            if let newline = tail.firstIndex(of: 0x0A) {
                payload.append(contentsOf: tail.suffix(from: tail.index(after: newline)))
            }
        }
        if data.count <= target {
            payload.append(data)
        } else {
            let tail = data.suffix(target + 1)
            if let newline = tail.dropLast().firstIndex(of: 0x0A) {
                payload.append(contentsOf: tail.suffix(from: tail.index(after: newline)))
            } else {
                // A single oversized line has no usable boundary inside the retained window.
                payload.append(contentsOf: data.suffix(target))
            }
        }
        let directory = fileURL.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(
            atPath: tempURL.path,
            contents: payload,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL, options: .usingNewMetadataOnly)
        _ = chmod(fileURL.path, 0o600)
        fileHandle = nil
        try handle.close()
    }

    /// 关闭文件句柄
    nonisolated func close(permanently: Bool = false) {
        queue.sync {
            if permanently {
                isPermanentlyClosed = true
            }
            if let handle = fileHandle {
                fileHandle = nil
                do {
                    try handle.synchronize()
                    try handle.close()
                } catch {
                    print("❌ 日志文件写入失败: \(error.localizedDescription)")
                }
            }
        }
    }
}
