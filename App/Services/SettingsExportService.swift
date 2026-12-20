//
//  SettingsExportService.swift
//  Kairos
//
//  Created by Claude on 2026/01/09.
//
//  ## 设计说明
//  - 100% 原生 API 实现（NSSavePanel / NSOpenPanel / JSONEncoder）
//  - 无 Shell 调用
//  - 完整的错误处理
//

import Foundation
import AppKit
import UniformTypeIdentifiers

/// 设置导出/导入服务
///
/// ## 功能
/// - 导出当前所有配置到 .kairos 文件
/// - 从 .kairos 文件解析配置（不负责写入，写入时机由调用方决定）
///
/// ## 技术实现
/// - 文件格式：JSON（内部） + .kairos（扩展名）
/// - 对话框：NSSavePanel / NSOpenPanel（100% 原生）
/// - 编解码：JSONEncoder / JSONDecoder
@MainActor
final class SettingsExportService {

    // MARK: - Singleton

    static let shared = SettingsExportService()

    private init() {}

    // MARK: - Constants

    /// 文件扩展名
    private static let fileExtension = "kairos"

    /// 文件名前缀
    private static let fileNamePrefix = "Kairos_Settings"

    // MARK: - Export

    /// 导出设置到用户选择的位置
    ///
    /// ## 流程
    /// 1. 收集当前所有配置
    /// 2. 显示 NSSavePanel 让用户选择保存位置
    /// 3. 序列化为 JSON 并写入文件
    ///
    /// - Returns: 导出结果
    func exportSettings(includeAPIKeys: Bool = false) async -> ExportResult {
        AppLogger.info("📤 开始导出设置 (包含 API Key: \(includeAPIKeys))")

        // 1. 收集当前配置
        let exportData: KairosExportData
        do {
            exportData = try collectCurrentSettings(includeAPIKeys: includeAPIKeys)
        } catch {
            return .failure(error: error)
        }

        // 2. 显示保存对话框
        guard let saveURL = await showSavePanel() else {
            AppLogger.info("用户取消导出")
            return .cancelled
        }

        // 3. 序列化并写入文件
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            let jsonData = try encoder.encode(exportData)
            if includeAPIKeys {
                let directory = saveURL.deletingLastPathComponent()
                let tempURL = directory.appendingPathComponent(".\(saveURL.lastPathComponent).\(UUID().uuidString).tmp")
                guard FileManager.default.createFile(
                    atPath: tempURL.path,
                    contents: jsonData,
                    attributes: [.posixPermissions: 0o600]
                ) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                defer { try? FileManager.default.removeItem(at: tempURL) }
                _ = try FileManager.default.replaceItemAt(saveURL, withItemAt: tempURL, options: .usingNewMetadataOnly)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: saveURL.path)
            } else {
                try jsonData.write(to: saveURL, options: .atomic)
            }

            AppLogger.info("✅ 设置导出成功: \(saveURL.lastPathComponent)")
            return .success(url: saveURL)

        } catch {
            AppLogger.error("❌ 设置导出失败: \(error.localizedDescription)")
            return .failure(error: error)
        }
    }

    // MARK: - Import

    /// 从用户选择的文件读取并解析设置
    ///
    /// ## 流程
    /// 1. 显示 NSOpenPanel 让用户选择文件
    /// 2. 读取并反序列化 JSON
    ///
    /// ## 说明
    /// 本方法只负责解析，**不会写入任何存储**。是否应用、何时应用
    /// 由调用方决定（通常先弹窗让用户确认，确认后再调用方自行落盘），
    /// 避免用户在确认弹窗里点"取消"后配置已经被静默覆盖。
    ///
    /// - Returns: 导入结果
    func importSettings() async -> ImportResult {
        AppLogger.info("📥 开始导入设置")

        // 1. 显示打开对话框
        guard let openURL = await showOpenPanel() else {
            AppLogger.info("用户取消导入")
            return .cancelled
        }

        // 2. 读取并解析文件
        do {
            let jsonData = try Data(contentsOf: openURL)

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            let importData = try decoder.decode(KairosExportData.self, from: jsonData)

            AppLogger.info("✅ 设置文件解析成功: \(importData.appControlScenes.count) 个应用场景, \(importData.dnsControlScenes.count) 个 DNS 场景")
            return .success(data: importData)

        } catch {
            AppLogger.error("❌ 设置导入失败: \(error.localizedDescription)")
            return .failure(error: SettingsImportError.reading(error))
        }
    }

    // MARK: - Private Methods - Data Collection

    /// 收集当前所有配置
    private func collectCurrentSettings(includeAPIKeys: Bool) throws -> KairosExportData {
        let appScenes = try SceneStorage.loadScenes()
        let dnsScenes = try DNSSceneStorage.shared.loadScenes()
        let apiKeys = includeAPIKeys ? APIKeyExportData(from: APIKeyManager.shared) : .empty
        let mihomoConfig = try MihomoConfigService().loadConfig()

        AppLogger.debug("收集配置: \(appScenes.count) 个应用场景, \(dnsScenes.count) 个 DNS 场景")

        return KairosExportData(
            appControlScenes: appScenes,
            dnsControlScenes: dnsScenes,
            apiKeys: apiKeys,
            mihomoConfig: mihomoConfig,
            includesAPIKeys: includeAPIKeys
        )
    }

    // MARK: - Private Methods - Panels

    /// 显示保存对话框
    ///
    /// - Returns: 用户选择的保存 URL，取消则返回 nil
    private func showSavePanel() async -> URL? {
        let panel = NSSavePanel()

        // 配置对话框
        panel.title = L10n.string("导出 Kairos 设置")
        panel.message = L10n.string("选择保存位置")
        panel.nameFieldLabel = L10n.string("文件名:")
        panel.nameFieldStringValue = generateFileName()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowsOtherFileTypes = false

        // 设置允许的文件类型
        if let utType = UTType(filenameExtension: Self.fileExtension) {
            panel.allowedContentTypes = [utType]
        }

        // 显示对话框
        let response = await panel.begin()

        guard response == .OK else {
            return nil
        }

        return panel.url
    }

    /// 显示打开对话框
    ///
    /// - Returns: 用户选择的文件 URL，取消则返回 nil
    private func showOpenPanel() async -> URL? {
        let panel = NSOpenPanel()

        // 配置对话框
        panel.title = L10n.string("导入 Kairos 设置")
        panel.message = L10n.string("选择要导入的配置文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        // 设置允许的文件类型
        if let utType = UTType(filenameExtension: Self.fileExtension) {
            panel.allowedContentTypes = [utType]
        }

        // 显示对话框
        let response = await panel.begin()

        guard response == .OK else {
            return nil
        }

        return panel.url
    }

    // MARK: - Private Methods - Utilities

    /// 生成导出文件名
    ///
    /// 格式：Kairos_Settings_20260109_094532.kairos
    private func generateFileName() -> String {
        let timestamp = Date().formatted(
            Date.FormatStyle()
                .year(.defaultDigits)
                .month(.twoDigits)
                .day(.twoDigits)
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
                .second(.twoDigits)
                .locale(Locale(identifier: "en_US_POSIX"))
        ).replacingOccurrences(of: "/", with: "")
         .replacingOccurrences(of: ":", with: "")
         .replacingOccurrences(of: ", ", with: "_")
         .replacingOccurrences(of: " ", with: "")
        return "\(Self.fileNamePrefix)_\(timestamp).\(Self.fileExtension)"
    }
}

// MARK: - Result Types

extension SettingsExportService {
    /// 导出结果
    enum ExportResult {
        case success(url: URL)
        case cancelled
        case failure(error: Error)

        var isSuccess: Bool {
            if case .success = self { return true }
            return false
        }
    }

    /// 导入结果
    enum ImportResult {
        case success(data: KairosExportData)
        case cancelled
        case failure(error: Error)

        var isSuccess: Bool {
            if case .success = self { return true }
            return false
        }

        /// 获取导入的数据（仅成功时有值）
        var importedData: KairosExportData? {
            if case .success(let data) = self { return data }
            return nil
        }
    }
}
