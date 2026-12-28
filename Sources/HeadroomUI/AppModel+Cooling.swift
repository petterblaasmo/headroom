import Foundation
import HeadroomCore

/// Keeping cool: running agents' compilers gently while the Mac is hot. What to slow and when is `Cooling`'s
/// call; this carries it out and keeps the record.
extension AppModel {
    /// `mode` is a test's own; otherwise the setting decides.
    func considerCooling(_ next: Snapshot, mode: HeatMode? = nil) {
        guard actsOnProcesses else { return }
        let mode = mode ?? settings.heat
        let now = next.system.timestamp
        // Another mode starts from full speed.
        if let coolingMode, coolingMode != mode { stopCooling(at: now) }
        coolingMode = mode
        let handsOff = Set(next.workloads.filter { settings.leavesAlone($0.project) }.map(\.id))
        for step in cooling.step(next, mode: mode, handsOff: handsOff, now: now) {
            if case .restore(let one, let why) = step { restore(one, in: next, at: now, why: why) }
        }
        // Also whatever joined since the last sample: a new build in a checkout that is already slowed.
        for one in cooling.slowed {
            guard let workload = next.workload(one.id) else { continue }
            let fresh = Set(cooling.compiling(workload, in: next)).subtracting(slowedPIDs[one.id] ?? [])
            guard !fresh.isEmpty else { continue }
            ProcessControl.slow(Array(fresh))
            slowedPIDs[one.id, default: []].formUnion(fresh)
        }
        slowed = cooling.slowed
    }

    /// Whether its builds have been slowed for as long as they may be, and now finish at full speed.
    func isFinishing(_ workload: Workload) -> Bool { snapshot.map { cooling.isFinishing(workload, in: $0) } ?? false }

    /// A person wants this one done: full speed, and left alone for a while.
    public func fullSpeed(_ id: String) {
        guard let one = cooling.slowed.first(where: { $0.id == id }) else { return }
        let now = Date()
        cooling.letGo(id, now: now)
        slowed = cooling.slowed
        restore(one, in: snapshot, at: now, why: nil)
    }

    /// Everything back to full speed. `wait` writes the record before returning, for the moment the app quits.
    public func stopCooling(at now: Date = Date(), wait: Bool = false) {
        for one in cooling.letGoAll() { restore(one, in: snapshot, at: now, why: .cooled, wait: wait) }
        slowed = []
    }

    private func restore(_ one: Cooling.Slowed, in snapshot: Snapshot?, at now: Date, why: Cooling.Why?, wait: Bool = false) {
        // What the slowed ones started since is slowed too, though it was never asked for by name.
        let current = snapshot.flatMap { next in next.workload(one.id).map { next.compiling($0) } } ?? []
        ProcessControl.fullSpeed(Array((slowedPIDs[one.id] ?? []).union(current)))
        slowedPIDs[one.id] = nil
        guard recordsHistory, let history else { return }
        let reason = one.temperature.map { "the Mac was at \(Format.temperature($0))" } ?? "Headroom is set to Cool"
        let end = why == nil ? ", then let through by you" : why == .tooLong ? ", then left to finish" : ""
        let event = HistoryEvent(at: one.since, kind: .slow, subject: one.title, seconds: now.timeIntervalSince(one.since), note: reason + end)
        if wait { history.record(event) } else { reloadToday { $0.record(event) } }
    }
}
