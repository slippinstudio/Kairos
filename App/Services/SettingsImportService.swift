import Foundation

/// Commit scene files before publishing preferences or changing running automation.
struct SettingsImportService {
    let appStorage: SceneFileStorage<NetworkScene>
    let dnsStorage: SceneFileStorage<DNSScene>

    @MainActor
    static func apply(_ data: KairosExportData) throws -> String? {
        let transaction = try Self(appStorage: SceneStorage.fileStorage(), dnsStorage: DNSSceneStorage.shared.fileStorage())
        return try transaction.apply(data, configService: MihomoConfigService(), apiKeyManager: .shared)
    }

    @MainActor
    func apply(_ data: KairosExportData, configService: MihomoConfigService, apiKeyManager: APIKeyManager) throws -> String? {
        // Imported identity belongs to the exporting machine; resolve locally before any writes.
        let (config, warning) = try configService.resolvingImportedHostApp(in: data.mihomoConfig)
        let configSnapshot = configService.rawSnapshot()
        try commitSceneFiles(data) {
            try configService.saveConfig(config)
            if data.containsAPIKeys {
                let previousKeys = APIKeyExportData(from: apiKeyManager)
                do {
                    try data.apiKeys.apply(to: apiKeyManager)
                } catch {
                    configService.restoreSnapshot(configSnapshot)
                    apiKeyManager.ipinfoToken = previousKeys.ipinfoToken
                    apiKeyManager.ipapiKey = previousKeys.ipapiKey
                    apiKeyManager.dbipKey = previousKeys.dbipKey
                    apiKeyManager.ipwhoisKey = previousKeys.ipwhoisKey
                    apiKeyManager.abuseipdbKey = previousKeys.abuseipdbKey
                    apiKeyManager.ip2locationKey = previousKeys.ip2locationKey
                    apiKeyManager.ipregistryKey = previousKeys.ipregistryKey
                    throw error
                }
            }
        }
        return warning
    }

    func commitSceneFiles(_ data: KairosExportData, saveConfig: () throws -> Void = {}) throws {
        let scenes = try data.normalizedScenes()
        // Capture original bytes, not decoded models, including the absence of a file.
        let appSnapshot = try appStorage.snapshot()
        let dnsSnapshot = try dnsStorage.snapshot()
        do {
            try appStorage.save(scenes.apps)
            try dnsStorage.save(scenes.dns)
            try saveConfig()
        } catch {
            let originalError = error
            var rollbackErrors: [String] = []
            do { try appStorage.restore(appSnapshot) } catch { rollbackErrors.append(error.localizedDescription) }
            do { try dnsStorage.restore(dnsSnapshot) } catch { rollbackErrors.append(error.localizedDescription) }
            if !rollbackErrors.isEmpty {
                throw SettingsImportError.rollbackFailed(originalError, rollbackErrors)
            }
            throw originalError
        }
    }
}

enum SettingsImportError: LocalizedError {
    case reading(Error)
    case rollbackFailed(Error, [String])

    var errorDescription: String? {
        switch self {
        case .reading(let error):
            switch error {
            case DecodingError.keyNotFound(let key, let context):
                return L10n.format("配置文件缺少字段：%@", (context.codingPath + [key]).map(\.stringValue).joined(separator: "."))
            case DecodingError.valueNotFound(_, let context), DecodingError.typeMismatch(_, let context):
                return L10n.format("配置文件字段无效：%@", context.codingPath.map(\.stringValue).joined(separator: "."))
            default:
                return error.localizedDescription
            }
        case .rollbackFailed(let error, let failures):
            return L10n.format("导入失败：%@；恢复原配置也失败：%@", error.localizedDescription, failures.joined(separator: "; "))
        }
    }
}
