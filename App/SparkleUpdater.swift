#if SPARKLE_UPDATER
import AppKit
import MaceyKit
import Sparkle

/// Sparkle behind `AppUpdating`. The only file that imports Sparkle, compiled in Distribution alone.
///
/// A scheduled check opens a window only when Sparkle proposes immediate focus: the app launched
/// recently, or the Mac was idle. Otherwise the update waits in `pendingVersion` until the user
/// checks for updates.
@MainActor
final class SparkleUpdater: NSObject, AppUpdating {
    private var controller: SPUStandardUpdaterController!
    var onPendingChange: (@MainActor () -> Void)?
    private(set) var pendingVersion: String? {
        didSet {
            if pendingVersion != oldValue { onPendingChange?() }
        }
    }

    /// nil when the build has no version, feed or key to update with.
    static func make(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> SparkleUpdater? {
        AppVersion.canUpdate(info: info) ? SparkleUpdater() : nil
    }

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self
        )
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func start() {
        controller.startUpdater()
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }
}

extension SparkleUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        if !handleShowingUpdate { pendingVersion = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pendingVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingVersion = nil
    }
}
#endif
