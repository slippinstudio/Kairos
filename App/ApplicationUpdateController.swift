import Observation
import Sparkle

@MainActor
@Observable
final class ApplicationUpdateController: NSObject, SPUUpdaterDelegate {
    static let shared = ApplicationUpdateController()

    private let allowedUpdateChannels: Set<String>
    @ObservationIgnored private var availabilityObservation: NSKeyValueObservation?
    @ObservationIgnored private var updaterController: SPUStandardUpdaterController?

    private(set) var canCheckForUpdates = false

    private override init() {
        let updateChannel = Bundle.main.object(forInfoDictionaryKey: "KairosUpdateChannel") as? String
        let channels = Self.allowedChannels(for: updateChannel)
        allowedUpdateChannels = channels ?? []
        super.init()

        guard channels != nil else {
            AppLogger.error("Unsupported Kairos update channel: \(updateChannel ?? "<missing>"); updates disabled")
            return
        }
        guard (Bundle.main.object(forInfoDictionaryKey: "KairosUpdaterEnabled") as? String)?
            .localizedCaseInsensitiveCompare("YES") == .orderedSame else {
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        updaterController = controller
        availabilityObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated {
                self?.canCheckForUpdates = updater.canCheckForUpdates
            }
        }
    }

    func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        allowedUpdateChannels
    }

    private static func allowedChannels(for updateChannel: String?) -> Set<String>? {
        switch updateChannel {
        case "stable": []
        case "beta": ["beta"]
        case "alpha": ["alpha", "beta"]
        default: nil
        }
    }
}
