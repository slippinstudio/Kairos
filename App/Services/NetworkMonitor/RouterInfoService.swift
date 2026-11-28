//
//  RouterInfoService.swift
//  Kairos
//
//  Created by SlippinDylan on 2026/01/04.
//

import Foundation
import SystemConfiguration

/// Reads IPv4 state locally. Gateway MAC lookup belongs to the privileged Helper.
nonisolated final class RouterInfoService: Sendable {
    struct NetworkInfo: Identifiable, Sendable {
        let id = UUID()
        let displayName: String
        let interface: String
    }

    func getRouterIP() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Kairos" as CFString, nil, nil) else {
            AppLogger.error("❌ 无法创建 SCDynamicStore")
            return nil
        }
        let state = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        return state?["Router"] as? String
    }

    func getAllActiveNetworks() -> [NetworkInfo] {
        guard let preferences = SCPreferencesCreate(nil, "Kairos" as CFString, nil),
              let location = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(location) as? [SCNetworkService],
              let store = SCDynamicStoreCreate(nil, "Kairos" as CFString, nil, nil) else {
            AppLogger.error(L10n.string("无法获取网络服务"))
            return []
        }

        var seen: Set<String> = []
        var networks: [NetworkInfo] = []
        for service in services where SCNetworkServiceGetEnabled(service) {
            guard let interface = SCNetworkServiceGetInterface(service),
                  let name = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let displayName = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?,
                  seen.insert(name).inserted else { continue }

            let key = "State:/Network/Interface/\(name)/IPv4" as CFString
            let state = SCDynamicStoreCopyValue(store, key) as? [String: Any]
            guard let addresses = state?["Addresses"] as? [String], !addresses.isEmpty else { continue }
            networks.append(NetworkInfo(displayName: displayName, interface: name))
        }
        return networks.sorted { $0.interface < $1.interface }
    }
}
