import Foundation
import Observation

@MainActor
@Observable
final class SettingsViewModel {
    var mihomo: Result<MihomoConfig, Error>
    var apiKeys: APIKeySettingsDraft

    private var savedMihomo: Result<MihomoConfig, Error>
    private var savedAPIKeys: APIKeySettingsDraft
    private let configService: MihomoConfigService
    private let apiKeyManager: APIKeyManager

    var hasChanges: Bool {
        if apiKeys != savedAPIKeys { return true }
        if case .success(let draft) = mihomo, case .success(let saved) = savedMihomo {
            return draft != saved
        }
        return false
    }

    convenience init() {
        self.init(configService: MihomoConfigService(), apiKeyManager: .shared)
    }

    init(configService: MihomoConfigService, apiKeyManager: APIKeyManager) {
        self.configService = configService
        self.apiKeyManager = apiKeyManager
        let config = Result { try configService.loadConfig() }
        let keys = APIKeySettingsDraft(from: apiKeyManager)
        mihomo = config
        savedMihomo = config
        apiKeys = keys
        savedAPIKeys = keys
    }

    func reload() {
        mihomo = Result { try configService.loadConfig() }
        apiKeys = APIKeySettingsDraft(from: apiKeyManager)
        savedMihomo = mihomo
        savedAPIKeys = apiKeys
    }

    var apiKeyLoadError: String? { apiKeyManager.loadError }

    var canSaveConfiguration: Bool {
        if case .success = mihomo { return true }
        return apiKeyManager.loadError == nil && apiKeys != savedAPIKeys
    }

    func retryConfigurationLoad() {
        mihomo = Result { try configService.loadConfig() }
        savedMihomo = mihomo
    }

    func retryAPIKeyLoad() {
        apiKeyManager.loadAPIKeys()
        apiKeys = APIKeySettingsDraft(from: apiKeyManager)
        savedAPIKeys = apiKeys
    }

    func save() throws {
        let shouldSaveAPIKeys = apiKeys != savedAPIKeys
        let shouldSaveMihomo: Bool
        switch mihomo {
        case .success(let draft):
            let saved = try savedMihomo.get()
            shouldSaveMihomo = draft != saved || !shouldSaveAPIKeys
        case .failure(let error):
            guard shouldSaveAPIKeys else { throw error }
            shouldSaveMihomo = false
        }

        let configSnapshot = configService.rawSnapshot()
        let savedMihomoBefore = savedMihomo
        if case .success(let draft) = mihomo, shouldSaveMihomo {
            let saved = try savedMihomo.get()
            let config = draft.appBundlePath == saved.appBundlePath
                ? draft
                : try configService.resolvingHostApp(in: draft)
            try configService.saveConfig(config)
            mihomo = .success(config)
            savedMihomo = .success(config)
        }

        if shouldSaveAPIKeys {
            let previousKeys = APIKeySettingsDraft(from: apiKeyManager)
            do {
                try apiKeys.apply(to: apiKeyManager)
            } catch {
                if shouldSaveMihomo {
                    configService.restoreSnapshot(configSnapshot)
                    savedMihomo = savedMihomoBefore
                }
                // Keep in-memory credentials consistent with what remains persisted on disk.
                previousKeys.assign(to: apiKeyManager)
                throw error
            }
            apiKeys = APIKeySettingsDraft(from: apiKeyManager)
            savedAPIKeys = apiKeys
        }
    }
}

struct APIKeySettingsDraft: Equatable {
    var ipinfoToken: String
    var ipapiKey: String
    var dbipKey: String
    var ipwhoisKey: String
    var abuseipdbKey: String
    var ip2locationKey: String
    var ipregistryKey: String

    @MainActor
    init(from manager: APIKeyManager) {
        ipinfoToken = manager.ipinfoToken
        ipapiKey = manager.ipapiKey
        dbipKey = manager.dbipKey
        ipwhoisKey = manager.ipwhoisKey
        abuseipdbKey = manager.abuseipdbKey
        ip2locationKey = manager.ip2locationKey
        ipregistryKey = manager.ipregistryKey
    }

    @MainActor
    func assign(to manager: APIKeyManager) {
        manager.ipinfoToken = ipinfoToken
        manager.ipapiKey = ipapiKey
        manager.dbipKey = dbipKey
        manager.ipwhoisKey = ipwhoisKey
        manager.abuseipdbKey = abuseipdbKey
        manager.ip2locationKey = ip2locationKey
        manager.ipregistryKey = ipregistryKey
    }

    @MainActor
    func apply(to manager: APIKeyManager) throws {
        assign(to: manager)
        try manager.saveAPIKeys()
    }
}
