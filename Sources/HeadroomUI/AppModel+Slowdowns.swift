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

    /// Short of memory, or kept from it by something Headroom has paused.
    public var isShort: Bool { slowSince != nil || !holds.isEmpty }
    /// Hot, or being cooled down. In Cool, builds run gently whatever the temperature, so that says nothing.
    public var isHot: Bool { hotSince != nil || (settings.heat == .balanced && !slowed.isEmpty) }

    /// Hot once the last half minute was, and until it is five degrees cooler, so the menu does not flicker.
    func trackHeat(_ next: Snapshot) {
        let now = next.system.timestamp
        let window = lastHalfMinute.compactMap(\.system.temperature)
        guard window.count >= 5 else { return }
        let celsius = window.reduce(0, +) / Double(window.count)
        if hotSince == nil, celsius >= HeatDay.hotAt { hotSince = now }
        if hotSince != nil, celsius < HeatDay.hotAt - 5 { hotSince = nil }
    }

    var lastHalfMinute: [Snapshot] {
        guard let now = recent.last?.system.timestamp else { return [] }
        return recent.filter { now.timeIntervalSince($0.system.timestamp) <= 30 }
    }

    /// Who draws the power, averaged over the last half minute.
    public var heatSources: [HeatSource] { HeatSource.averaged(lastHalfMinute) }

    /// What the power chart draws: the last hour, or the last minutes until there are enough of those.
    public var chart: [PowerPoint] {
        guard hour.count < 5 else { return hour }
        let since = hour.last?.at.addingTimeInterval(60) ?? .distantPast
        return hour + systemHistory.filter { $0.timestamp >= since }.compactMap { stats in stats.watts.map { PowerPoint(at: stats.timestamp, watts: $0) } }
    }

    /// Reads today's moments and what Headroom did from the history.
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
            let activity = history.events(since: since.addingTimeInterval(-86_400))
            let hour = history.rows(since: Date().addingTimeInterval(-3_600)).compactMap { row in
                row.watts.map { PowerPoint(at: row.minute, watts: $0) }
            }
            await MainActor.run {
                self.moments = day.moments
                self.tally = day.tally
                self.activity = activity
                self.heatToday = day.heat
                self.hour = hour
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
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            center.setNotificationCategories(notificationCategories())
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
        let handler = NotificationHandler { [weak self] in
            self?.performNotificationAction()
        } onResume: { [weak self] id in
            guard let self, let workload = self.snapshot?.workload(id) else { return }
            self.resume(workload)
        }
        notificationHandler = handler
        UNUserNotificationCenter.current().delegate = handler
    }
}

/// Receives the notification's button press. Callbacks arrive off the main thread, so it hops over.
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let category = "slowdown"
    static let fix = "fix"
    static let reliefCategory = "relief"
    static let resume = "resume"
    private let onFix: @MainActor @Sendable () -> Void
    private let onResume: @MainActor @Sendable (String) -> Void

    init(onFix: @escaping @MainActor @Sendable () -> Void, onResume: @escaping @MainActor @Sendable (String) -> Void) {
        self.onFix = onFix
        self.onResume = onResume
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        switch response.actionIdentifier {
        case Self.fix:
            await onFix()
        case Self.resume:
            guard let id = response.notification.request.content.userInfo["workload"] as? String else { return }
            await onResume(id)
        default:
            break
        }
    }

    /// Shows the banner even while the menu is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
