import Foundation
import HeadroomCore
import UserNotifications

/// Noticing a slowdown while it happens, telling the user why, and keeping today's slow moments.
extension AppModel {
    /// Tracks the last minute of samples and flips `slowSince` when the Mac starts or stops lagging.
    func trackSlowdown(_ next: Snapshot) {
        recent.append(next)
        recent.removeAll { next.system.timestamp.timeIntervalSince($0.system.timestamp) > 60 }
        // Judge only a full minute, so a few seconds of pressure at launch don't count.
        guard let first = recent.first, next.system.timestamp.timeIntervalSince(first.system.timestamp) >= 50 else { return }
        let slow = SlowMoments.isSlow(window: recent.map(\.system))
        if slow, slowSince == nil {
            slowSince = first.system.timestamp
        } else if !slow, slowSince != nil {
            slowSince = nil
            refreshMoments()
        }
    }

    /// Reads today's moments and memory line from the history.
    public func refreshMoments() {
        reloadToday()
    }

    /// Runs `work` on the history, then reads today back from it, all off the main thread.
    func reloadToday(after work: (@Sendable (History) -> Void)? = nil) {
        guard recordsHistory, let history else { return }
        let since = Calendar.current.startOfDay(for: Date())
        Task.detached(priority: .utility) { [self] in
            work?(history)
            let day = history.day(since: since)
            await MainActor.run {
                self.moments = day.moments
                self.dayLine = day.line
            }
        }
    }

    /// Keeps Claude's headline with the slowdown it explains, so the timeline can show it later.
    func remember(_ diagnosis: Diagnosis) {
        guard slowSince != nil else { return }
        let reason = MomentReason(at: Date(), text: diagnosis.headline)
        reloadToday { $0.recordReason(reason) }
    }

    /// One notification per slowdown, with the first fix as its button.
    func notifySlowdown(_ body: String, action: SuggestedAction?) {
        guard isBundled, let slowSince, notifiedSlowdown != slowSince else { return }
        notifiedSlowdown = slowSince
        notificationAction = action
        let content = UNMutableNotificationContent()
        content.title = "Your Mac is slowing down"
        content.body = body
        if action != nil { content.categoryIdentifier = NotificationHandler.category }
        let label = action?.label
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            if let label {
                let fix = UNNotificationAction(identifier: NotificationHandler.fix, title: label)
                center.setNotificationCategories([UNNotificationCategory(identifier: NotificationHandler.category, actions: [fix],
                                                                         intentIdentifiers: [])])
            }
            try? await center.add(UNNotificationRequest(identifier: "slowdown", content: content, trigger: nil))
        }
    }

    /// The notification's button: runs the fix if what it targets is still there.
    func performNotificationAction() {
        guard let action = notificationAction else { return }
        notificationAction = nil
        if let id = action.causeID, snapshot?.cause(id) == nil { return }
        perform(action)
    }

    func startNotifications() {
        guard isBundled, notificationHandler == nil else { return }
        let handler = NotificationHandler { [weak self] in self?.performNotificationAction() }
        notificationHandler = handler
        UNUserNotificationCenter.current().delegate = handler
    }
}

/// Receives the notification's button press. Callbacks arrive off the main thread, so it hops over.
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let category = "slowdown"
    static let fix = "fix"
    private let onFix: @MainActor @Sendable () -> Void

    init(onFix: @escaping @MainActor @Sendable () -> Void) {
        self.onFix = onFix
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == Self.fix else { return }
        await onFix()
    }

    /// Shows the banner even while the menu is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
