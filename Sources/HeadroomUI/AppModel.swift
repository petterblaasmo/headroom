import AppKit
import Foundation
import HeadroomCore
import Observation

extension String {
    var abbreviatingWithTildeInPath: String { (self as NSString).abbreviatingWithTildeInPath }
}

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

    public private(set) var diagnosis: Diagnosis?
    public private(set) var diagnosisActions: [SuggestedAction] = []
    public private(set) var isDiagnosing = false
    public private(set) var diagnosisError: String?
    /// Ask Claude on its own when things turn critical, at most every few minutes.
    public var autoExplain: Bool {
        didSet { UserDefaults.standard.set(autoExplain, forKey: "autoExplain") }
    }

    public var settings: HeadroomSettings {
        didSet {
            try? settings.save()
            let thresholds = settings.thresholds
            Task { await monitor.setThresholds(thresholds) }
        }
    }
    public private(set) var gateState = BuildGate.State()
    public private(set) var hookInstalled = false

    public enum Page: Sendable { case overview, disk, ask, why }
    public var page = Page.overview
    // Disk janitor state; the logic is in AppModel+Disk.swift.
    public internal(set) var diskReport = DiskReport.load()
    public internal(set) var scanProgress: ScanProgress?
    public var selection: Set<String> = []
    public internal(set) var cleanupAdvice: CleanupAdvice?
    public internal(set) var isAdvising = false
    public internal(set) var adviceError: String?
    public internal(set) var cleaning: (done: Int, total: Int)?
    public internal(set) var cleanResult: CleanResult?
    public var confirmingClean = false
    // History and the Ask box; the logic is in AppModel+Ask.swift.
    @ObservationIgnored let history = History()
    @ObservationIgnored var recordsHistory = true
    @ObservationIgnored var minuteSnapshots: [Snapshot] = []
    @ObservationIgnored var lastPrune = Date.distantPast
    public internal(set) var askTurns: [AskTurn] = []
    public internal(set) var isAsking = false
    public var askDraft = ""
    // Slowdowns; the logic is in AppModel+Slowdowns.swift.
    /// When the current slowdown began, or nil while the Mac keeps up.
    public internal(set) var slowSince: Date?
    /// Today's slow moments, oldest first.
    public internal(set) var moments: [SlowMoment] = []
    @ObservationIgnored var recent: [Snapshot] = []
    @ObservationIgnored var notificationAction: SuggestedAction?
    @ObservationIgnored var notifiedSlowdown: Date?
    @ObservationIgnored var notificationHandler: NotificationHandler?

    private let monitor: Monitor
    private var loop: Task<Void, Never>?
    private let historyLength = 200
    private var systemHistory: [SystemStats] = []
    private var lastAutoExplain: Date?
    private var lastAutoFindings: Set<String> = []
    /// What Claude's diagnosis acts on; it is dropped once one of these is gone.
    private var diagnosisTargets: Set<String> = []
    let isBundled = Bundle.main.bundleIdentifier != nil

    public init() {
        autoExplain = UserDefaults.standard.object(forKey: "autoExplain") as? Bool ?? true
        let settings = HeadroomSettings.load()
        self.settings = settings
        monitor = Monitor(thresholds: settings.thresholds, repoLookupWait: 0)
        refreshHookStatus()
    }

    public func refreshHookStatus() {
        let text = (try? String(contentsOf: HookInstaller.settingsFile(), encoding: .utf8)) ?? "{}"
        hookInstalled = (try? OrderedJSON.parse(text)).map(HookInstaller.isInstalled(in:)) ?? false
    }

    /// Adds the PreToolUse hook to Claude Code's settings so agents' builds go through the gate.
    public func installHook() {
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/headroom").path
        let link = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/headroom").path
        let path = FileManager.default.isExecutableFile(atPath: link) ? link : cli
        do {
            let file = try HookInstaller.install(cli: path, timeout: settings.maxWaitSeconds + 60)
            notice = "Build gate added to \(file.path.abbreviatingWithTildeInPath). New agent sessions use it."
        } catch {
            notice = "Could not update Claude Code settings: \(error.localizedDescription)"
        }
        refreshHookStatus()
    }

    public func uninstallHook() {
        _ = try? HookInstaller.uninstall()
        refreshHookStatus()
        notice = "Build gate removed from Claude Code settings."
    }

    public func start(interval: Duration = .seconds(3)) {
        guard loop == nil else { return }
        startNotifications()
        refreshMoments()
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
        if settings.gateEnabled { gateState = BuildGate.readState() }
        systemHistory.append(s)
        if systemHistory.count > historyLength { systemHistory.removeFirst(systemHistory.count - historyLength) }
        // Forget pauses for processes that are gone.
        paused = paused.filter { _, pids in pids.contains(where: ProcessControl.isAlive) }
        if let diagnosis {
            // Quitting or ending something Claude pointed at changes the picture, so its headline no longer holds.
            if diagnosisTargets.allSatisfy({ next.cause($0) != nil }) {
                diagnosisActions = diagnosis.validated(against: next)
            } else {
                self.diagnosis = nil
                diagnosisActions = []
                diagnosisTargets = []
            }
        }
        trackSlowdown(next)
        considerAutoExplain(next)
        considerDiskScan(next)
        recordMinute(next)
    }

    // MARK: Claude

    public func explain(automatic: Bool = false) async {
        guard let snapshot, !isDiagnosing else { return }
        guard let backend = DiagnosisService.backend() else {
            diagnosisError = DiagnosisError.noBackend.localizedDescription
            return
        }
        isDiagnosing = true
        diagnosisError = nil
        defer { isDiagnosing = false }
        let settings = DiagnosisSettings()
        do {
            let result = try await DiagnosisService.diagnose(
                snapshot: snapshot, trend: TrendSummary(Array(systemHistory.suffix(100))), paused: Set(paused.keys),
                disk: diskReport, effort: automatic ? settings.autoEffort : settings.manualEffort, backend: backend)
            diagnosis = result
            diagnosisActions = result.validated(against: self.snapshot ?? snapshot)
            diagnosisTargets = result.targets(in: self.snapshot ?? snapshot)
            remember(result)
            if automatic { notifySlowdown(result.headline, action: diagnosisActions.first) }
        } catch {
            diagnosisError = error.localizedDescription
        }
    }

    /// Asks Claude once when a slowdown starts, and again if it drags on for 15 minutes with a different cause.
    private func considerAutoExplain(_ snapshot: Snapshot) {
        guard autoExplain, isBundled, let slowSince, !isDiagnosing else { return }
        let warnings = snapshot.findings.filter { $0.severity >= .warning }
        guard DiagnosisService.backend() != nil else {
            notifySlowdown(warnings.first?.title ?? "Memory is running low.", action: warnings.first?.actions.first)
            return
        }
        let findings = Set(warnings.map(\.id))
        let now = Date()
        if let last = lastAutoExplain {
            let elapsed = now.timeIntervalSince(last)
            let askedThisTime = last >= slowSince
            // At most every 10 minutes, so a Mac that keeps tipping over doesn't ask Claude each time.
            guard (!askedThisTime && elapsed > 600) || (elapsed > 900 && findings != lastAutoFindings) else { return }
        }
        lastAutoExplain = now
        lastAutoFindings = findings
        Task { await explain(automatic: true) }
    }

    /// For screenshots and previews.
    func setDemoGate() {
        hookInstalled = true
        gateState = BuildGate.State(waiting: [
            BuildGate.Ticket(pid: 1, cwd: "/w/feat/export", command: "swift build"),
            BuildGate.Ticket(pid: 2, cwd: "/w/fix/tabs", command: "swift test"),
        ])
    }

    /// For screenshots and previews.
    func setDiagnosis(_ diagnosis: Diagnosis) {
        self.diagnosis = diagnosis
        if let snapshot {
            diagnosisActions = diagnosis.validated(against: snapshot)
            diagnosisTargets = diagnosis.targets(in: snapshot)
        }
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
