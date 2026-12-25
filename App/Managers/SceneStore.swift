import Foundation
import Observation

/// Application-level single source of truth for app-control and DNS-control scenes.
@MainActor
@Observable
final class SceneStore {
    private(set) var appScenes: [NetworkScene] = []
    private(set) var dnsScenes: [DNSScene] = []
    private(set) var appSceneLoadError: String?
    private(set) var dnsSceneLoadError: String?

    private let networkMonitor: NetworkMonitor

    init(networkMonitor: NetworkMonitor) {
        self.networkMonitor = networkMonitor
    }

    /// Loads both scene stores independently so corruption in one does not block the other.
    @discardableResult
    func loadScenes() -> [String] {
        var loadedApps = appScenes
        var loadedDNS = dnsScenes
        var errors: [String] = []

        do {
            loadedApps = try SceneStorage.loadScenes()
            appScenes = loadedApps
            appSceneLoadError = nil
        } catch {
            AppLogger.error("加载应用控制场景失败", error: error)
            appSceneLoadError = error.localizedDescription
            errors.append(error.localizedDescription)
        }

        do {
            loadedDNS = try DNSSceneStorage.shared.loadScenes()
            dnsScenes = loadedDNS
            dnsSceneLoadError = nil
        } catch {
            AppLogger.error("加载 DNS 场景失败", error: error)
            dnsSceneLoadError = error.localizedDescription
            errors.append(error.localizedDescription)
        }

        networkMonitor.startMonitoring(scenes: loadedApps, dnsScenes: loadedDNS)
        if appSceneLoadError == nil {
            networkMonitor.updateScenes(loadedApps)
        }
        if dnsSceneLoadError == nil {
            networkMonitor.updateDNSScenes(loadedDNS)
        }
        return errors
    }

    func upsertAppScene(_ scene: NetworkScene) throws {
        var updated = appScenes
        if let index = updated.firstIndex(where: { $0.id == scene.id }) {
            updated[index] = scene
        } else {
            updated.append(scene)
        }
        try persistAppScenes(updated)
    }

    func updateAppScene(_ scene: NetworkScene) throws {
        let updated = appScenes.map { $0.id == scene.id ? scene : $0 }
        try persistAppScenes(updated)
    }

    func deleteAppScene(id: UUID) throws {
        try persistAppScenes(appScenes.filter { $0.id != id })
    }

    func upsertDNSScene(_ scene: DNSScene) throws {
        var updated = dnsScenes
        if let index = updated.firstIndex(where: { $0.id == scene.id }) {
            updated[index] = scene
        } else {
            updated.append(scene)
        }
        try persistDNSScenes(updated)
    }

    func updateDNSScene(_ scene: DNSScene) throws {
        let updated = dnsScenes.map { $0.id == scene.id ? scene : $0 }
        try persistDNSScenes(updated)
    }

    func deleteDNSScene(id: UUID) throws {
        try persistDNSScenes(dnsScenes.filter { $0.id != id })
    }

    func applyImportedScenes(appScenes: [NetworkScene], dnsScenes: [DNSScene]) {
        self.appScenes = appScenes
        self.dnsScenes = dnsScenes
        appSceneLoadError = nil
        dnsSceneLoadError = nil
        networkMonitor.startMonitoring(scenes: appScenes, dnsScenes: dnsScenes)
        networkMonitor.updateScenes(appScenes)
        networkMonitor.updateDNSScenes(dnsScenes)
    }

    private func persistAppScenes(_ updated: [NetworkScene]) throws {
        try SceneStorage.saveScenes(updated)
        appScenes = updated
        appSceneLoadError = nil
        networkMonitor.updateScenes(updated)
    }

    private func persistDNSScenes(_ updated: [DNSScene]) throws {
        try DNSSceneStorage.shared.saveScenes(updated)
        dnsScenes = updated
        dnsSceneLoadError = nil
        networkMonitor.updateDNSScenes(updated)
    }
}
