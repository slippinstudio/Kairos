import AppKit
import UniformTypeIdentifiers

@MainActor
enum AppControlPresentation {
    private static var iconCache: [String: NSImage] = [:]
    private static let maxCachedIcons = 64

    static func name(for reference: String) -> String {
        guard reference.hasPrefix("/") || reference.hasPrefix("~/") else { return reference }
        return URL(fileURLWithPath: reference).deletingPathExtension().lastPathComponent
    }

    static func icon(for reference: String) -> NSImage {
        if let cached = iconCache[reference] {
            return cached
        }
        let image: NSImage
        do {
            let application = try AppControlService(permissionManager: nil).resolve(reference)
            image = NSWorkspace.shared.icon(forFile: application.url.path)
        } catch {
            // An unavailable application remains editable and uses the generic application icon.
            image = NSWorkspace.shared.icon(for: .applicationBundle)
        }
        if iconCache.count >= maxCachedIcons {
            iconCache.removeAll()
        }
        iconCache[reference] = image
        return image
    }
}
