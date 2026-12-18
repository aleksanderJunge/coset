import AppKit
import Combine

#if COSET_NIGHTLY
    /// Local builds have no release feed. Keep Sparkle and all embedded
    /// updater executables out of the Nightly's runtime entirely.
    final class Updates {
        static let shared = Updates()
        let enabled = false
        var canRestart: (() -> Bool)?
        func start() {}
        func check() {}
    }
#else
    import Sparkle

    /// One updater for the entire application, including all project windows.
    /// Sparkle verifies the signed feed and archive and handles replacement.
    final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate {
        static let shared = Updates()
        private lazy var controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        private var immediateInstall: (() -> Void)?
        private var started = false
        @Published private(set) var version = ""
        @Published private(set) var ready = false
        @Published private(set) var automaticChecks = false
        @Published private(set) var automaticInstall = false
        @Published private(set) var problem = ""
        @Published private(set) var lastCheck: Date?
        @Published var dismissed = false
        var visible: Bool { !version.isEmpty && !dismissed }
        var enabled: Bool { Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String != nil }
        var canRestart: (() -> Bool)?

        func start() {
            guard enabled, !started else { return }
            started = true
            controller.startUpdater()
            let updater = controller.updater
            // Sparkle permits an additional startup check in this same run loop
            // turn. It manages subsequent periodic checks and honours opt-out.
            refresh()
            if updater.automaticallyChecksForUpdates { updater.checkForUpdatesInBackground() }
        }
        func refresh() {
            guard enabled, started else { return }
            let updater = controller.updater
            automaticChecks = updater.automaticallyChecksForUpdates
            automaticInstall = updater.automaticallyDownloadsUpdates
            lastCheck = updater.lastUpdateCheckDate
        }
        func setChecks(_ enabled: Bool) {
            controller.updater.automaticallyChecksForUpdates = enabled
            refresh()
        }
        func setInstallation(_ enabled: Bool) {
            controller.updater.automaticallyDownloadsUpdates = enabled
            refresh()
        }
        func check() {
            guard enabled else { return }
            dismissed = false
            if ready {
                restart()
                return
            }
            if controller.updater.canCheckForUpdates { controller.checkForUpdates(nil) }
        }
        func restart() {
            guard ready, let install = immediateInstall else { return }
            guard canRestart?() != false else { return }
            install()
        }
        func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
            problem = ""
            version = item.displayVersionString
            dismissed = false
        }
        func updater(
            _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
            immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
        ) -> Bool {
            // Already verified and staged. Do not interrupt a writing session.
            // On normal quit Sparkle installs even without invoking this block.
            immediateInstall = immediateInstallHandler
            version = item.displayVersionString
            ready = true
            dismissed = false
            return true
        }
        func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
            guard !ready else { return }
            version = ""
            let err = error as NSError
            problem = err.code == 1001 ? "" : err.localizedDescription
            refresh()
        }
        func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
            if !ready { version = "" }
            refresh()
        }
    }
#endif
