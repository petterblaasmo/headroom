import AppKit
import HeadroomCore

/// Keeping cool: running what agents run gently while the Mac is hot. What to slow and when is `Cooling`'s call;
/// this carries it out and keeps the record.
extension AppModel {
    /// `mode` is a test's own; otherwise the setting decides.
    func considerCooling(_ next: Snapshot, mode: HeatMode? = nil) {
        guard actsOnProcesses else { return }
        let mode = mode ?? settings.heat
        let now = next.system.timestamp
        // Another mode starts from full speed.
        if let coolingMode, coolingMode != mode { stopCooling(at: now) }
        coolingMode = mode
        cooling.inFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Only looked up while it matters: it takes a look at every file each of them has open.
        if !cooling.slowed.isEmpty || next.system.temperature.map({ $0 >= cooling.tuning.coolAt }) ?? false {
            cooling.serving = Set(cooling.mayServe(in: next).filter(ProcessControl.listens))
        }
        let handsOff = leftAlone(next)
        for step in cooling.step(next, mode: mode, handsOff: handsOff, now: now) {
            if case .restore(let one, let why) = step { restore(one, in: next, at: now, why: why) }
        }
        // Also whatever joined since the last sample, such as a new build in a checkout that is already slowed, and
        // not what left it, such as an app the person has now brought to the front.
        // As one, since a shell that becomes the compiler it starts goes from one part to the other.
        var wanted: [String: Set<Int32>] = [:]
        for one in cooling.slowed {
            wanted[one.key] = next.workload(one.id).map { Set(cooling.pids($0, one.part, in: next)) } ?? []
        }
        let before = allSlowedPIDs
        if wanted != slowedPIDs { slowedPIDs = wanted }
        ProcessControl.slow(Array(allSlowedPIDs.subtracting(before)))
        ProcessControl.fullSpeed(Array(before.subtracting(allSlowedPIDs)))
        releaseStrays(next)
        slowed = cooling.slowed
    }

    private var allSlowedPIDs: Set<Int32> { slowedPIDs.values.reduce(into: []) { $0.formUnion($1) } }

    /// What a slowed command starts is born slowed, and stays so when the command is gone. A dev server, another
    /// agent or a daemon started that way was never meant to be slow, so everything new gets its full speed. That
    /// changes nothing for a process that has it.
    private func releaseStrays(_ next: Snapshot) {
        let all = Set(next.causes.flatMap(\.pids))
        defer { pidsBefore = all }
        if slowedPIDs.isEmpty, mayHaveStrays { sweep() }
        guard !slowedPIDs.isEmpty else { return }
        mayHaveStrays = true
        ProcessControl.fullSpeed(Array(all.subtracting(pidsBefore).subtracting(allSlowedPIDs)))
    }

    /// Once nothing is to be slowed any more, nothing is: also what was started too late to be in any sample.
    private func sweep() {
        mayHaveStrays = false
        sweepAll()
    }

    private func leftAlone(_ snapshot: Snapshot) -> Set<String> {
        Set(snapshot.workloads.filter { settings.leavesAlone($0.project) }.map(\.id))
    }

    /// Whether more of what agents run would be slowed if it stays hot.
    var hasMoreToSlow: Bool { snapshot.map { cooling.hasMore(in: $0, handsOff: leftAlone($0)) } ?? false }

    /// Whether what it runs has been slowed for as long as it may be, and now finishes at full speed.
    func isFinishing(_ workload: Workload) -> Bool { snapshot.map { cooling.isFinishing(workload, in: $0) } ?? false }

    /// A person wants this one done: full speed, and left alone for a while.
    public func fullSpeed(_ id: String) {
        let parts = cooling.slowed.filter { $0.id == id }
        guard !parts.isEmpty else { return }
        let now = Date()
        cooling.letGo(id, now: now)
        slowed = cooling.slowed
        for one in parts { restore(one, in: snapshot, at: now, why: nil) }
    }

    /// Everything back to full speed. `wait` writes the record before returning, for the moment the app quits.
    public func stopCooling(at now: Date = Date(), wait: Bool = false) {
        for one in cooling.letGoAll() { restore(one, in: snapshot, at: now, why: .cooled, wait: wait) }
        slowed = []
        if mayHaveStrays { sweep() }
    }

    private func restore(_ one: Cooling.Slowed, in snapshot: Snapshot?, at now: Date, why: Cooling.Why?, wait: Bool = false) {
        // What the slowed ones started since is slowed too, though it was never asked for by name.
        let current = snapshot.flatMap { next in next.workload(one.id).map { workload in workload.causeIDs.compactMap(next.cause).flatMap(\.pids) } } ?? []
        // Its other part may stay slowed.
        let kept = slowedPIDs.filter { $0.key != one.key }.values.reduce(into: Set<Int32>()) { $0.formUnion($1) }
        ProcessControl.fullSpeed(Array((slowedPIDs[one.key] ?? []).union(current).subtracting(kept)))
        slowedPIDs[one.key] = nil
        guard recordsHistory, let history else { return }
        let reason = one.temperature.map { "the Mac was at \(Format.temperature($0))" } ?? "Headroom is set to Cool"
        let what = one.part == .rest ? "tests and scripts, " : "builds, "
        let end = why == nil ? ", then let through by you" : why == .tooLong ? ", then left to finish" : ""
        let event = HistoryEvent(at: one.since, kind: .slow, subject: one.title, seconds: now.timeIntervalSince(one.since), note: what + reason + end)
        if wait { history.record(event) } else { reloadToday { $0.record(event) } }
    }
}
