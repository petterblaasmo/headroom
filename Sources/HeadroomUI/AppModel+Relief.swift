import Foundation
import HeadroomCore
import UserNotifications

/// Stepping in: freezing the heaviest agent's builds when memory runs short, and letting them go again.
/// What to do and when is `Relief`'s call; this carries it out and keeps the record.
extension AppModel {
    /// Whether this run may signal real processes: the installed app watching the real Mac, never a demo,
    /// a render or a test, whose process ids are made up.
    var actsOnProcesses: Bool { actsInTests || (isBundled && recordsHistory && !onlyWatches) }

    func considerRelief(_ next: Snapshot) {
        guard actsOnProcesses else { return }
        let now = next.system.timestamp
        guard settings.stepsIn else {
            for hold in relief.letGoAll() { release(hold, at: now) }
            holds = []
            return
        }
        // Frozen processes that ended some other way leave nothing to let go.
        for hold in relief.holds where paused[hold.id] == nil {
            relief.forget(hold.id)
            record(hold, until: now)
        }
        let held = Set(relief.holds.map(\.id))
        // What a person froze is theirs to resume, whether a whole workload or one build in it.
        // So is the work of a project they said to leave alone.
        let theirs = Set(next.workloads.filter { workload in
            settings.leavesAlone(workload.project)
                || (!held.contains(workload.id) && (paused[workload.id] != nil || workload.causeIDs.contains { paused[$0] != nil }))
        }.map(\.id))
        relief.tuning.longestHold = settings.longestPause
        // A compiler that started between the sample and the pause is frozen with the rest a sample later.
        for hold in relief.holds {
            guard let workload = next.workload(hold.id), let frozen = paused[hold.id] else { continue }
            let stragglers = Set(next.pausable(workload, .tools)).subtracting(frozen)
            guard !stragglers.isEmpty else { continue }
            ProcessControl.pause(Array(stragglers))
            paused[hold.id] = frozen + stragglers.sorted()
        }
        for step in relief.step(next, handsOff: theirs, working: agentsWorking(next), now: now) {
            switch step {
            case .pause(let hold):
                ProcessControl.pause(hold.pids)
                paused[hold.id] = hold.pids
                pausedSince[hold.id] = hold.since
                notifyRelief(hold)
            case .resume(let hold, _):
                release(hold, at: now)
            }
        }
        holds = relief.holds
    }

    /// The workloads whose T3 Code agent is in the middle of a turn. Only asked while memory is short, since
    /// asking costs a little, and the first answers are in by the time anything is paused.
    private func agentsWorking(_ next: Snapshot) -> Set<String> {
        guard Relief.strained(next.system) else { return [] }
        let prefix = "work:/"
        let roots = next.workloads
            .filter { $0.id.hasPrefix(prefix) && !$0.agentIDs.isEmpty && !next.pausable($0, .tools).isEmpty }
            .map { String($0.id.dropFirst(prefix.count - 1)) }
        return Set(agentThreads.working(roots).map { "work:\($0)" })
    }

    /// Lets a hold's processes run again and writes the pause into the day's record.
    func release(_ hold: Relief.Hold, at now: Date, wait: Bool = false) {
        ProcessControl.resume(paused[hold.id] ?? hold.pids)
        paused[hold.id] = nil
        pausedSince[hold.id] = nil
        record(hold, until: now, wait: wait)
    }

    /// `wait` writes before returning, for the moment the app quits.
    private func record(_ hold: Relief.Hold, until now: Date, wait: Bool = false) {
        guard recordsHistory, let history else { return }
        let event = HistoryEvent(at: hold.since, kind: .pause, subject: hold.title,
                                 seconds: now.timeIntervalSince(hold.since), bytes: hold.bytes,
                                 note: hold.agentWorking ? "memory was short and nothing idle was big enough" : "memory was short")
        if wait {
            history.record(event)
        } else {
            reloadToday { $0.record(event) }
        }
    }

    /// A person resumed something Headroom froze: it stays theirs for a while.
    func letGo(_ id: String) {
        guard let hold = relief.holds.first(where: { $0.id == id }) else { return }
        let now = Date()
        relief.letGo(id, now: now)
        holds = relief.holds
        release(hold, at: now)
    }

    /// How long a workload has been frozen, if it is.
    public func pausedFor(_ workload: Workload) -> TimeInterval? {
        guard paused[workload.id] != nil else { return nil }
        let now = snapshot?.system.timestamp ?? Date()
        return pausedSince[workload.id].map { max(0, now.timeIntervalSince($0)) } ?? 0
    }

    /// At most one banner every ten minutes: on a bad evening the menu keeps the count, not the screen.
    func notifyRelief(_ hold: Relief.Hold) {
        guard isBundled else { return }
        if let last = lastReliefNotice, hold.since.timeIntervalSince(last) < 600 { return }
        lastReliefNotice = hold.since
        let content = UNMutableNotificationContent()
        content.title = "Paused \(hold.title)"
        content.body = "Memory ran short. \(hold.sentence)"
        content.categoryIdentifier = NotificationHandler.reliefCategory
        content.userInfo = ["workload": hold.id]
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            center.setNotificationCategories(notificationCategories())
            try? await center.add(UNNotificationRequest(identifier: "relief", content: content, trigger: nil))
        }
    }

    /// Both kinds of banner, since setting the categories replaces them all.
    func notificationCategories() -> Set<UNNotificationCategory> {
        let resume = UNNotificationAction(identifier: NotificationHandler.resume, title: "Resume Now")
        var categories: Set = [UNNotificationCategory(identifier: NotificationHandler.reliefCategory, actions: [resume],
                                                      intentIdentifiers: [])]
        if let label = notificationAction?.label {
            let fix = UNNotificationAction(identifier: NotificationHandler.fix, title: label)
            categories.insert(UNNotificationCategory(identifier: NotificationHandler.category, actions: [fix], intentIdentifiers: []))
        }
        return categories
    }
}
