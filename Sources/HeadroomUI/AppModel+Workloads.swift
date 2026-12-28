import AppKit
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
        for workload in workloads {
            paused[workload.id] = nil
            record(ended: workload, in: snapshot, note: "ended by you")
        }
        Task {
            await ProcessControl.terminate(pids)
            await refresh()
        }
        show(toast: workloads.count == 1 ? "Ending dev server" : "Ending \(workloads.count) dev servers")
    }

    /// Ends one workload's dev servers, in use or not: the person asked.
    public func endServers(of workload: Workload) {
        guard let snapshot else { return }
        let pids = snapshot.servers(workload)
        guard !pids.isEmpty else { return }
        notice = nil
        record(ended: workload, in: snapshot, note: "ended by you")
        Task {
            await ProcessControl.terminate(pids)
            await refresh()
        }
        show(toast: "Ending dev server")
    }

    /// Opens what a server serves in the browser.
    public func open(port: Int) {
        guard let url = URL(string: "http://localhost:\(port)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Switched on, ends the dev servers nothing has been connected to for the time the rule gives, with no
    /// agent beside them, or sooner once T3 Code says every thread in the checkout is settled. Never while a
    /// thread there is working, and never a project that is left alone.
    func considerServers(_ next: Snapshot, enabled: Bool? = nil, after: TimeInterval? = nil) {
        endingServers = endingServers.filter { next.workload($0) != nil }
        guard actsOnProcesses, enabled ?? settings.endsServers else { return }
        let prefix = "work:"
        let roots = next.workloads.filter { !$0.leftoverIDs.isEmpty && $0.id.hasPrefix(prefix + "/") }
            .map { String($0.id.dropFirst(prefix.count)) }
        // A server's fate is decided over minutes, so a minute-old answer does.
        let threads = roots.isEmpty ? [:] : agentThreads.activities(roots, fresh: 60)
        for workload in next.workloads where !endingServers.contains(workload.id) && !settings.leavesAlone(workload.project) {
            let activity = workload.id.hasPrefix(prefix) ? threads[String(workload.id.dropFirst(prefix.count))] : nil
            guard workload.serversMayEnd(after: after ?? settings.endServersAfter, threads: activity) else { continue }
            let pids = next.leftovers(workload)
            guard !pids.isEmpty else { continue }
            endingServers.insert(workload.id)
            let why = "nothing connected for \(Format.minutes(workload.quietFor))"
            record(ended: workload, in: next, note: activity == .settled ? "\(why) and its T3 Code thread is settled" : why)
            Task { await ProcessControl.terminate(pids) }
        }
    }

    private func record(ended workload: Workload, in snapshot: Snapshot, note: String) {
        guard recordsHistory else { return }
        let event = HistoryEvent(at: snapshot.system.timestamp, kind: .ended, subject: workload.title,
                                 seconds: workload.quietFor, bytes: snapshot.serverBytes(workload), note: note)
        reloadToday { $0.record(event) }
    }
}

/// Simulators: booted for a test and then left, each holds a few gigabytes until someone shuts it down.
extension AppModel {
    /// Shuts one simulator down because the person asked.
    public func shutDown(_ simulator: Cause) {
        guard let snapshot else { return }
        notice = nil
        shut(simulator, at: snapshot.system.timestamp, note: "shut down by you")
        show(toast: "Shutting down \(simulator.title)")
    }

    /// Switched on, shuts down the simulators nothing has been done in for the time the rule gives, or for half
    /// an hour while no T3 Code thread is working anywhere. Never one that is left alone.
    func considerSimulators(_ next: Snapshot, enabled: Bool? = nil, after: TimeInterval? = nil) {
        shuttingDown = shuttingDown.filter { next.cause($0) != nil }
        guard actsOnProcesses, enabled ?? settings.shutsSimulators else { return }
        // A test that passes its own time gets exactly that.
        let idleMac = after == nil && !next.simulators.isEmpty ? !(agentsWorkingAnywhere(next) ?? true) : false
        let wait = after ?? Simulators.shutAfter(settings.shutSimulatorsAfter, agentsWorking: idleMac ? false : nil)
        for simulator in next.unusedSimulators(after: wait) where !settings.leavesAlone(simulator.title) {
            let why = "unused for \(Format.minutes(simulator.quietFor))"
            let sooner = idleMac && wait < settings.shutSimulatorsAfter
            shut(simulator, at: next.system.timestamp, note: sooner ? "\(why) while no T3 Code thread was working" : why)
        }
    }

    /// Whether a T3 Code thread is working in any checkout an agent sits in; nil until T3 Code has answered for
    /// each. With no agent on the Mac, none is.
    private func agentsWorkingAnywhere(_ next: Snapshot) -> Bool? {
        let prefix = "work:"
        let roots = next.workloads.filter { !$0.agentIDs.isEmpty && $0.id.hasPrefix(prefix + "/") }
            .map { String($0.id.dropFirst(prefix.count)) }
        guard !roots.isEmpty else { return false }
        let answers = agentThreads.activities(roots, fresh: 60)
        if answers.values.contains(.working) { return true }
        return answers.count == roots.count ? false : nil
    }

    private func shut(_ simulator: Cause, at date: Date, note: String) {
        guard let id = simulator.simulatorID, !shuttingDown.contains(simulator.id) else { return }
        shuttingDown.insert(simulator.id)
        if recordsHistory {
            let event = HistoryEvent(at: date, kind: .shutDown, subject: simulator.title, seconds: simulator.quietFor,
                                     bytes: simulator.footprint, note: note)
            reloadToday { $0.record(event) }
        }
        let run = shutSimulator
        Task {
            let done = await Task.detached { run(id) }.value
            if !done {
                shuttingDown.remove(simulator.id)
                notice = "Couldn’t shut down \(simulator.title)."
            }
            await refresh()
        }
    }
}

/// Doing what the first page suggests.
extension AppModel {
    /// Closes test browsers because the person asked.
    public func closeBrowsers(_ browsers: [Cause]) {
        let pids = browsers.flatMap(\.pids)
        guard !pids.isEmpty, let snapshot else { return }
        notice = nil
        if recordsHistory {
            let events = browsers.map { browser in
                let place = snapshot.workloads.first { $0.browserIDs.contains(browser.id) }?.title ?? browser.title
                return HistoryEvent(at: snapshot.system.timestamp, kind: .closed, subject: place, seconds: browser.quietFor,
                                    bytes: browser.footprint, note: "closed by you")
            }
            reloadToday { history in events.forEach { history.record($0) } }
        }
        Task {
            await ProcessControl.terminate(pids)
            await refresh()
        }
        show(toast: browsers.count == 1 ? "Closing test browser" : "Closing \(browsers.count) test browsers")
    }

    public func perform(_ suggestion: Suggestion) {
        guard let snapshot else { return }
        switch suggestion.kind {
        case .simulator:
            if let simulator = snapshot.cause(suggestion.id) { shutDown(simulator) }
        case .servers:
            endLeftovers(of: suggestion.subjects.compactMap(snapshot.workload))
        case .browsers:
            closeBrowsers(suggestion.subjects.compactMap(snapshot.cause))
        case .app:
            if let app = snapshot.cause(suggestion.id) { restart(app) }
        }
    }

    /// Asks an app to quit and opens it again once it has. It may stop to ask about unsaved work, and it is
    /// only opened again after it has really gone; if the person cancels, nothing more happens.
    public func restart(_ app: Cause) {
        guard let path = app.appPath, let running = NSRunningApplication(processIdentifier: app.anchorPID) else { return }
        notice = nil
        guard running.terminate() else {
            notice = "\(app.title) didn’t quit."
            return
        }
        show(toast: "Restarting \(app.title)")
        Task {
            for _ in 0..<240 where !running.isTerminated { try? await Task.sleep(for: .milliseconds(500)) }
            guard running.isTerminated else { return }
            _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
            await refresh()
        }
    }
}
