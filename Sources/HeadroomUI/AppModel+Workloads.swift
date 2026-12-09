import Foundation
import HeadroomCore

/// Acting on a whole workload: everything one agent or checkout has running.
extension AppModel {
    public func isPaused(_ workload: Workload) -> Bool { paused[workload.id] != nil }

    /// Whether a cause is frozen, by itself or with the workload it is part of.
    public func isPaused(causeID: String) -> Bool {
        paused[causeID] != nil
            || (snapshot?.workloads.contains { paused[$0.id] != nil && $0.causeIDs.contains(causeID) } ?? false)
    }

    /// Whether there is anything in the workload to freeze.
    public func canPause(_ workload: Workload) -> Bool {
        !(snapshot?.pausable(workload, .everything).isEmpty ?? true)
    }

    /// Freezes what the workload is running. Its agent keeps its session and waits for the commands to finish.
    public func pause(_ workload: Workload) {
        guard let snapshot else { return }
        let pids = snapshot.pausable(workload, .everything)
        guard !pids.isEmpty else { return }
        notice = nil
        let failed = ProcessControl.pause(pids)
        paused[workload.id] = pids
        pausedSince[workload.id] = Date()
        // The row says it worked; only a failure needs words.
        if !failed.isEmpty { notice = "Couldn’t pause \(failed.count) of \(pids.count) processes." }
        Task { await refresh() }
    }

    public func resume(_ workload: Workload) {
        guard let pids = paused[workload.id] else { return }
        if holds.contains(where: { $0.id == workload.id }) {
            letGo(workload.id)
        } else {
            ProcessControl.resume(pids)
            paused[workload.id] = nil
            pausedSince[workload.id] = nil
        }
        show(toast: "\(workload.project) resumed")
        Task { await refresh() }
    }

    /// Ends dev servers nothing is connected to, and the test browsers left beside them.
    public func endLeftovers(of workloads: [Workload]) {
        guard let snapshot else { return }
        let pids = workloads.flatMap(snapshot.leftovers)
        guard !pids.isEmpty else { return }
        notice = nil
        for workload in workloads { paused[workload.id] = nil }
        Task {
            await ProcessControl.terminate(pids)
            await refresh()
        }
        show(toast: workloads.count == 1 ? "Ending dev server" : "Ending \(workloads.count) dev servers")
    }
}
