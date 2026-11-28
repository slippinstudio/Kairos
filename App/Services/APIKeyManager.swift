//
//  APIKeyManager.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/29.
//  Refactored on 2026/01/07 - 统一 API Key 管理
//
//  ## 设计理念
//  - 有免费 API 的数据源：未配置时使用免费 API，配置后使用付费 API
//  - 纯付费数据源：未配置时跳过，配置后启用
//

import Foundation
import Observation

enum APIKeyStorageError: LocalizedError {
    case unreadableCredentials(String)

    var errorDescription: String? {
        switch self {
        case .unreadableCredentials(let detail):
            detail
        }
    }
}

/// API 密钥管理器
///
/// ## 数据源分类
/// ### 有免费 API（配置 Key 后使用付费版获取更多数据）
/// - IPinfo: 50k/月免费，付费版数据更全
/// - ipapi.is: 匿名精简数据，配置 Key 后完整数据（额度由账户决定）
/// - DB-IP: 免费版基础数据，付费版完整数据
/// - IPWHOIS: 10k/月免费，付费版无限制
///
/// ### 纯付费数据源
/// - AbuseIPDB: 需要 API Key
/// - IP2Location: 需要 API Key
/// - ipregistry: 需要 API Key
@MainActor
@Observable
final class APIKeyManager {
    static let shared = APIKeyManager()
    private(set) var loadError: String?
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let credentialsURL: URL?

    // MARK: - API Keys (有免费 API 的数据源)

    /// IPinfo Token
    var ipinfoToken: String = ""

    /// ipapi.is API Key
    var ipapiKey: String = ""

    /// DB-IP API Key
    var dbipKey: String = ""

    /// IPWHOIS API Key
    var ipwhoisKey: String = ""

    // MARK: - API Keys (纯付费数据源)

    /// AbuseIPDB API Key
    var abuseipdbKey: String = ""

    /// IP2Location API Key
    var ip2locationKey: String = ""

    /// ipregistry API Key
    var ipregistryKey: String = ""

    // MARK: - UserDefaults Keys

    private enum Keys {
        static let ipinfoToken = "api_key_ipinfo"
        static let ipapiKey = "api_key_ipapi"
        static let dbipKey = "api_key_dbip"
        static let ipwhoisKey = "api_key_ipwhois"
        static let abuseipdbKey = "api_key_abuseipdb"
        static let ip2locationKey = "api_key_ip2location"
        static let ipregistryKey = "api_key_ipregistry"

        static let all = [
            ipinfoToken, ipapiKey, dbipKey, ipwhoisKey,
            abuseipdbKey, ip2locationKey, ipregistryKey
        ]
    }

    private struct StoredCredentials: Codable {
        var ipinfoToken: String
        var ipapiKey: String
        var dbipKey: String
        var ipwhoisKey: String
        var abuseipdbKey: String
        var ip2locationKey: String
        var ipregistryKey: String
    }

    // MARK: - Computed Properties (有免费 API 的数据源)

    /// IPinfo Token 是否已配置
    var hasIPinfoToken: Bool { !ipinfoToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// ipapi.is Key 是否已配置
    var hasIPAPIKey: Bool { !ipapiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// DB-IP Key 是否已配置
    var hasDBIPKey: Bool { !dbipKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// IPWHOIS Key 是否已配置
    var hasIPWHOISKey: Bool { !ipwhoisKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: - Computed Properties (纯付费数据源)

    /// AbuseIPDB Key 是否已配置
    var hasAbuseIPDBKey: Bool { !abuseipdbKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// IP2Location Key 是否已配置
    var hasIP2LocationKey: Bool { !ip2locationKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// ipregistry Key 是否已配置
    var hasIPRegistryKey: Bool { !ipregistryKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: - Statistics

    /// 是否配置了任意一个 API Key
    var hasAnyAPIKey: Bool {
        hasIPinfoToken || hasIPAPIKey || hasDBIPKey || hasIPWHOISKey ||
        hasAbuseIPDBKey || hasIP2LocationKey || hasIPRegistryKey
    }

    /// 已配置的 API Key 数量
    var configuredKeyCount: Int {
        [hasIPinfoToken, hasIPAPIKey, hasDBIPKey, hasIPWHOISKey,
         hasAbuseIPDBKey, hasIP2LocationKey, hasIPRegistryKey].filter { $0 }.count
    }

    /// 总数据源数量
    /// - 4 个有免费 API 的数据源始终可用
    /// - 3 个纯付费数据源按配置启用
    var totalEnabledSourceCount: Int {
        let freeSourceCount = 4  // IPinfo, ipapi.is, DB-IP, IPWHOIS 始终有免费版
        let paidSourceCount = [hasAbuseIPDBKey, hasIP2LocationKey, hasIPRegistryKey].filter { $0 }.count
        return freeSourceCount + paidSourceCount
    }

    // MARK: - Initialization

    init(userDefaults: UserDefaults = .standard, credentialsURL: URL? = nil) {
        self.userDefaults = userDefaults
        if let credentialsURL {
            self.credentialsURL = credentialsURL
        } else if userDefaults === UserDefaults.standard {
            self.credentialsURL = Self.defaultCredentialsURL()
        } else {
            // Isolated test UserDefaults stay in-memory/suite-scoped unless a file URL is explicitly injected.
            self.credentialsURL = nil
        }
        loadAPIKeys()
    }

    // MARK: - Persistence

    /// 加载 API Keys
    func loadAPIKeys() {
        AppLogger.debug("加载 API Keys")
        loadError = nil

        if let credentialsURL {
            let directory = credentialsURL.deletingLastPathComponent()
            if Self.isSymlink(at: directory) || Self.isSymlink(at: credentialsURL) {
                loadError = L10n.string("凭据文件路径不能是符号链接")
                AppLogger.error(loadError ?? "")
                return
            }

            if FileManager.default.fileExists(atPath: credentialsURL.path) {
                do {
                    let data = try Data(contentsOf: credentialsURL)
                    let decoded = try JSONDecoder().decode(StoredCredentials.self, from: data)
                    applyStoredCredentials(decoded)
                    clearLegacyUserDefaultsKeys()
                } catch {
                    let message = L10n.format("无法读取凭据文件：%@", error.localizedDescription)
                    loadError = message
                    AppLogger.error(message)
                    return
                }
            } else {
                loadFromUserDefaults()
                let hasLegacyValues = Keys.all.contains { userDefaults.object(forKey: $0) != nil }
                if hasLegacyValues {
                    do {
                        try writeCredentialsFile(to: credentialsURL)
                        clearLegacyUserDefaultsKeys()
                        AppLogger.info("已将 API Keys 迁移至受保护凭据文件")
                    } catch {
                        // Preserve legacy UserDefaults keys whenever migration write fails.
                        AppLogger.error("迁移 API Keys 到凭据文件失败，保留旧存储: \(error.localizedDescription)")
                    }
                }
            }
        } else {
            loadFromUserDefaults()
        }

        AppLogger.info("API Keys 加载完成: \(configuredKeyCount) 个已配置")
    }

    /// 保存 API Keys
    func saveAPIKeys(allowOverwriteCorrupt: Bool = false) throws {
        AppLogger.debug("保存 API Keys")

        if !allowOverwriteCorrupt, let loadError {
            throw APIKeyStorageError.unreadableCredentials(loadError)
        }

        normalizeFields()

        if let credentialsURL {
            try writeCredentialsFile(to: credentialsURL)
            clearLegacyUserDefaultsKeys()
        } else {
            saveToUserDefaults()
        }

        loadError = nil
        AppLogger.info("API Keys 保存成功: \(configuredKeyCount) 个已配置")
    }

    /// 清除所有 API Keys
    func clearAllAPIKeys() throws {
        AppLogger.debug("清除所有 API Keys")

        ipinfoToken = ""
        ipapiKey = ""
        dbipKey = ""
        ipwhoisKey = ""
        abuseipdbKey = ""
        ip2locationKey = ""
        ipregistryKey = ""

        try saveAPIKeys(allowOverwriteCorrupt: true)
        AppLogger.info("所有 API Keys 已清除")
    }

    // MARK: - Private Storage Helpers

    private static func defaultCredentialsURL() -> URL {
        let baseDirectory: URL
        if let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) {
            baseDirectory = appSupport
        } else {
            baseDirectory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        }
        return baseDirectory
            .appendingPathComponent("Kairos", isDirectory: true)
            .appendingPathComponent("credentials.json")
    }

    private func normalizeFields() {
        // Persist the same canonical credentials that requests use in this process.
        ipinfoToken = ipinfoToken.trimmingCharacters(in: .whitespacesAndNewlines)
        ipapiKey = ipapiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        dbipKey = dbipKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ipwhoisKey = ipwhoisKey.trimmingCharacters(in: .whitespacesAndNewlines)
        abuseipdbKey = abuseipdbKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ip2locationKey = ip2locationKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ipregistryKey = ipregistryKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadFromUserDefaults() {
        ipinfoToken = (userDefaults.string(forKey: Keys.ipinfoToken) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ipapiKey = (userDefaults.string(forKey: Keys.ipapiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        dbipKey = (userDefaults.string(forKey: Keys.dbipKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ipwhoisKey = (userDefaults.string(forKey: Keys.ipwhoisKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        abuseipdbKey = (userDefaults.string(forKey: Keys.abuseipdbKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ip2locationKey = (userDefaults.string(forKey: Keys.ip2locationKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ipregistryKey = (userDefaults.string(forKey: Keys.ipregistryKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveToUserDefaults() {
        userDefaults.set(ipinfoToken, forKey: Keys.ipinfoToken)
        userDefaults.set(ipapiKey, forKey: Keys.ipapiKey)
        userDefaults.set(dbipKey, forKey: Keys.dbipKey)
        userDefaults.set(ipwhoisKey, forKey: Keys.ipwhoisKey)
        userDefaults.set(abuseipdbKey, forKey: Keys.abuseipdbKey)
        userDefaults.set(ip2locationKey, forKey: Keys.ip2locationKey)
        userDefaults.set(ipregistryKey, forKey: Keys.ipregistryKey)
    }

    private func clearLegacyUserDefaultsKeys() {
        for key in Keys.all {
            userDefaults.removeObject(forKey: key)
        }
    }

    private func applyStoredCredentials(_ stored: StoredCredentials) {
        ipinfoToken = stored.ipinfoToken.trimmingCharacters(in: .whitespacesAndNewlines)
        ipapiKey = stored.ipapiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        dbipKey = stored.dbipKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ipwhoisKey = stored.ipwhoisKey.trimmingCharacters(in: .whitespacesAndNewlines)
        abuseipdbKey = stored.abuseipdbKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ip2locationKey = stored.ip2locationKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ipregistryKey = stored.ipregistryKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isSymlink(at url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private func writeCredentialsFile(to url: URL) throws {
        normalizeFields()
        let directory = url.deletingLastPathComponent()
        if Self.isSymlink(at: directory) || Self.isSymlink(at: url) {
            throw CocoaError(.fileWriteNoPermission)
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let payload = StoredCredentials(
            ipinfoToken: ipinfoToken,
            ipapiKey: ipapiKey,
            dbipKey: dbipKey,
            ipwhoisKey: ipwhoisKey,
            abuseipdbKey: abuseipdbKey,
            ip2locationKey: ip2locationKey,
            ipregistryKey: ipregistryKey
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)

        // Stage through a 0600 temp file and preserve the new file's metadata atomically.
        let tempURL = directory.appendingPathComponent(".credentials-\(UUID().uuidString).tmp")
        guard fileManager.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? fileManager.removeItem(at: tempURL) }

        _ = try fileManager.replaceItemAt(url, withItemAt: tempURL, options: .usingNewMetadataOnly)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
