//
//  MihomoConfigService.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/30.
//

import Foundation

/// Mihomo 配置管理服务
class MihomoConfigService {
    private let userDefaults: UserDefaults
    private let configKey = "mihomo_config"

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func resolvingHostApp(in draft: MihomoConfig) throws -> MihomoConfig {
        let path = (draft.appBundlePath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        return try resolvingHostApp(in: draft, path: path)
    }

    func resolvingImportedHostApp(in draft: MihomoConfig) throws -> (config: MihomoConfig, warning: String?) {
        let path = draft.appBundlePath.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            return (try resolvingHostApp(in: draft, path: path), nil)
        } catch CocoaError.fileReadNoSuchFile {
            return (try resolvingHostApp(in: draft, path: ""), L10n.string("本机未找到关联应用，已解除 Mihomo 应用关联。"))
        }
    }

    private func resolvingHostApp(in draft: MihomoConfig, path: String) throws -> MihomoConfig {
        var config = draft
        if path.isEmpty {
            config.appBundlePath = ""
            config.appBundleIdentifier = ""
            config.appDisplayName = ""
            return config
        }

        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), !path.contains("\0"), url.pathExtension.lowercased() == "app" else {
            throw HostAppPathError.invalidApplication
        }
        let resolvedURL = url.resolvingSymlinksInPath()
        let values = try resolvedURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard values.isDirectory == true,
              let bundle = Bundle(url: resolvedURL),
              bundle.infoDictionary?["CFBundlePackageType"] as? String == "APPL",
              let identifier = bundle.bundleIdentifier, !identifier.isEmpty else {
            throw HostAppPathError.invalidApplication
        }
        config.appBundlePath = path
        config.appBundleIdentifier = identifier
        config.appDisplayName = (bundle.infoDictionary?["CFBundleDisplayName"] as? String)
            ?? (bundle.infoDictionary?["CFBundleName"] as? String)
            ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return config
    }

    // MARK: - 配置读写

    /// 加载配置
    /// - Returns: Mihomo 配置,如果不存在则返回默认配置
    func loadConfig() throws -> MihomoConfig {
        AppLogger.debug("加载 Mihomo 配置")
        guard let storedValue = userDefaults.object(forKey: configKey) else {
            return .default
        }
        do {
            guard let data = storedValue as? Data else {
                throw CocoaError(.coderReadCorrupt)
            }
            return try JSONDecoder().decode(MihomoConfig.self, from: data)
        } catch {
            throw MihomoConfigurationError.reading(error)
        }
    }

    /// 保存配置
    /// - Parameter config: 要保存的配置
    func saveConfig(_ config: MihomoConfig) throws {
        let data = try JSONEncoder().encode(config)
        userDefaults.set(data, forKey: configKey)
    }

    func rawSnapshot() -> Any? {
        userDefaults.object(forKey: configKey)
    }

    func restoreSnapshot(_ snapshot: Any?) {
        if let snapshot {
            userDefaults.set(snapshot, forKey: configKey)
        } else {
            userDefaults.removeObject(forKey: configKey)
        }
    }

}

private enum HostAppPathError: LocalizedError {
    case invalidApplication

    var errorDescription: String? {
        L10n.string("无法读取该应用的信息，请确认选择的是有效的 App")
    }
}

enum MihomoConfigurationError: LocalizedError {
    case reading(Error)

    var errorDescription: String? {
        switch self {
        case .reading(let error):
            L10n.format("无法读取 Mihomo 配置：%@", error.localizedDescription)
        }
    }
}
