import AppKit
import Foundation
import HeadroomCore
import Observation

public struct HistoryPoint: Identifiable, Sendable {
    public var date: Date
    public var value: Double
    public var id: Date { date }
}

@MainActor
@Observable
public final class AppModel {
    public private(set) var snapshot: Snapshot?
    public private(set) var memoryHistory: [HistoryPoint] = []
    public private(set) var swapHistory: [HistoryPoint] = []
    public private(set) var cpuHistory: [HistoryPoint] = []
    public private(set) var diskHistory: [HistoryPoint] = []
    /// Causes this app froze with SIGSTOP. Resumed on quit so nothing is left frozen by accident.
    public private(set) var paused: [String: [Int32]] = [:]
    public var notice: String?

    private let monitor = Monitor()
    private var loop: Task<Void, Never>?
    private let historyLength = 200

    public init() {}

    public func start(interval: Duration = .seconds(3)) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    public func refresh() async {
        let next = await monitor.sample()
        apply(next)
    }

    func apply(_ next: Snapshot) {
        snapshot = next
        let s = next.system
        append(&memoryHistory, s.memoryUsedFraction, at: s.timestamp)
        append(&swapHistory, s.swapPerSec, at: s.timestamp)
        append(&cpuHistory, s.cpuUser + s.cpuSystem, at: s.timestamp)
        append(&diskHistory, s.diskReadPerSec + s.diskWritePerSec, at: s.timestamp)
        // Forget pauses for processes that are gone.
        paused = paused.filter { _, pids in pids.contains(where: ProcessControl.isAlive) }
    }

    private func append(_ series: inout [HistoryPoint], _ value: Double, at date: Date) {
        series.append(HistoryPoint(date: date, value: value))
        if series.count > historyLength { series.removeFirst(series.count - historyLength) }
    }

    public func isPaused(_ cause: Cause) -> Bool { paused[cause.id] != nil }

    public func perform(_ action: SuggestedAction) {
        let cause = action.causeID.flatMap { snapshot?.cause($0) }
        switch action.kind {
        case .pause:
            guard let cause else { return }
            let failed = ProcessControl.pause(cause.pids)
            paused[cause.id] = cause.pids
            notice = failed.isEmpty ? "Paused \(cause.title). Resume it when there is room." : "Could not pause \(failed.count) of \(cause.pids.count) processes."
        case .resume:
            let pids = cause.map { Array(Set($0.pids).union(paused[$0.id] ?? [])) } ?? action.causeID.flatMap { paused[$0] } ?? []
            ProcessControl.resume(pids)
            if let id = action.causeID { paused[id] = nil }
            notice = "Resumed \(cause?.title ?? "processes")."
        case .terminate:
            guard let cause else { return }
            if let id = action.causeID { paused[id] = nil }
            Task { await ProcessControl.terminate(cause.pids) }
            notice = "Ending \(cause.title)…"
        case .killProcess:
            guard let pid = action.pid else { return }
            Task { await ProcessControl.terminate([pid], grace: 2) }
            notice = "Ending process \(pid)…"
        case .quitApp:
            guard let cause, let app = NSRunningApplication(processIdentifier: cause.anchorPID) else { return }
            notice = app.terminate() ? "Asked \(cause.title) to quit." : "\(cause.title) did not accept the quit request."
        case .revealInFinder:
            guard let root = cause?.repo?.root ?? cause?.appPath else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)])
        }
        Task { await refresh() }
    }

    public func resumeAllPaused() {
        for pids in paused.values { ProcessControl.resume(pids) }
        paused.removeAll()
    }
}
