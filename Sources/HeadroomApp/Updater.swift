import AppKit
import HeadroomUI
import Sparkle

/// Keeps the app up to date with Sparkle: looks once a day, fetches and verifies a new version in the
/// background, and restarts into it at a moment when nobody would notice.
@MainActor
final class Updater: NSObject {
    private let model: AppModel
    private var sparkle: SPUUpdater!
    private var updates: Updates!
    /// Sparkle's way to install what it has downloaded and open it again.
    private var install: (() -> Void)?
    private var wait: Task<Void, Never>?

    /// Only a release says where new versions come from. A build made from source must not replace itself
    /// with someone else's.
    init?(model: AppModel) {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return nil }
        self.model = model
        super.init()
        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: self)
        sparkle = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do {
            try sparkle.start()
        } catch {
            NSLog("Headroom cannot update itself: \(error.localizedDescription)")
            return nil
        }
        updates = Updates(
            isAutomatic: isAutomatic,
            setAutomatic: { [weak self] on in
                self?.sparkle.automaticallyChecksForUpdates = on
                self?.sparkle.automaticallyDownloadsUpdates = on
            },
            check: { [weak self] in self?.sparkle.checkForUpdates() },
            restart: { [weak self] in self?.install?() })
        model.updates = updates
    }

    private var isAutomatic: Bool { sparkle.automaticallyChecksForUpdates && sparkle.automaticallyDownloadsUpdates }

    /// A menu bar app is rarely quit, so waiting for that would leave a new version lying for weeks.
    private func restartWhenQuiet() {
        wait?.cancel()
        wait = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if updates.isAutomatic, model.canRestart() { install?() }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

extension Updater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        install = immediateInstallHandler
        updates.waiting = .downloaded(item.displayVersionString)
        restartWhenQuiet()
        return true
    }
}

extension Updater: @preconcurrency SPUStandardUserDriverDelegate {
    /// A version that cannot be installed silently is a line in the menu, not a window over someone's work.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { updates.waiting = .found(update.displayVersionString) }
    }

    func standardUserDriverWillFinishUpdateSession() {
        if case .found = updates.waiting { updates.waiting = nil }
        // Sparkle's own window has a switch for this too.
        updates.isAutomatic = isAutomatic
    }
}
