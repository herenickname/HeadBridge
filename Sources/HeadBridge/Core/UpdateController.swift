import Combine
import Foundation
import Sparkle

@MainActor
final class UpdateController: ObservableObject {
    @Published private(set) var automaticallyChecksForUpdates: Bool
    @Published private(set) var automaticallyDownloadsUpdates: Bool

    private let standardController: SPUStandardUpdaterController?
    let updatesAvailable: Bool

    init(startingUpdater: Bool = true) {
        #if HEADBRIDGE_LOCAL_BUILD
        // A local build must not be replaced by an older public release.
        updatesAvailable = false
        standardController = nil
        automaticallyChecksForUpdates = false
        automaticallyDownloadsUpdates = false
        #else
        updatesAvailable = true
        let controller = SPUStandardUpdaterController(
            startingUpdater: startingUpdater,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        standardController = controller
        automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        automaticallyDownloadsUpdates = controller.updater.automaticallyDownloadsUpdates
        #endif
    }

    var versionDescription: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "—"
        let build = info["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    func checkForUpdates() {
        standardController?.checkForUpdates(nil)
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        guard let standardController else { return }
        standardController.updater.automaticallyChecksForUpdates = enabled
        automaticallyChecksForUpdates = enabled
    }

    func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        guard let standardController else { return }
        standardController.updater.automaticallyDownloadsUpdates = enabled
        automaticallyDownloadsUpdates = enabled
    }

    func refreshPreferences() {
        guard let standardController else { return }
        automaticallyChecksForUpdates = standardController.updater.automaticallyChecksForUpdates
        automaticallyDownloadsUpdates = standardController.updater.automaticallyDownloadsUpdates
    }
}
