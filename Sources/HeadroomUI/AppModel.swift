import AppKit
import Foundation
import HeadroomCore
import Observation

extension String {
    var abbreviatingWithTildeInPath: String { (self as NSString).abbreviatingWithTildeInPath }
}

@MainActor
@Observable
public final class AppModel {
    public private(set) var snapshot: Snapshot?
    /// Causes and workloads this app froze with SIGSTOP. Resumed on quit so nothing is left frozen by accident.
    public internal(set) var paused: [String: [Int32]] = [:] {
        didSet {
            // Only the installed app freezes real processes, so only it has anything to put right after a crash.
            if isBundled, paused != oldValue { PausedLedger.write(paused.values.flatMap { $0 }) }
        }
    }
    /// When each paused workload was frozen.
    public internal(set) var pausedSince: [String: Date] = [:]
    // Stepping in by itself; the logic is in AppModel+Relief.swift.
    /// The workloads Headroom froze on its own to make room.
    public internal(set) var holds: [Relief.Hold] = []
    // Keeping cool; the logic is in AppModel+Cooling.swift.
    /// The workloads whose compilers, or whose tests and scripts, run gently right now.
    public internal(set) var slowed: [Cooling.Slowed] = []
    @ObservationIgnored var cooling = Cooling()
    @ObservationIgnored var coolingMode: HeatMode?
    /// Every process in the sample before this one.
    @ObservationIgnored var pidsBefore: Set<Int32> = []
    /// Something was slowed since the last sweep, so something it started may be slow without being on any list.
    @ObservationIgnored var mayHaveStrays = false
    /// Gives everything of this user's its full speed. Only the installed app: a test would undo what that one does.
    @ObservationIgnored lazy var sweepAll: () -> Void = { [isBundled] in if isBundled { ProcessControl.fullSpeedEverywhere() } }
    /// Every process slowed and not yet put back, by workload and part.
    @ObservationIgnored var slowedPIDs: [String: Set<Int32>] = [:] {
        didSet {
            if isBundled, slowedPIDs != oldValue { PausedLedger.write(slowedPIDs.values.flatMap { $0 }, to: PausedLedger.slowedFile) }
        }
    }
    /// Set by anything that only draws the menu: nothing is paused, resumed or removed on its own then.
    @ObservationIgnored public var onlyWatches = false
    @ObservationIgnored var relief = Relief()
    @ObservationIgnored let agentThreads = AgentThreads()
    @ObservationIgnored var lastReliefNotice: Date?
    /// Workloads whose servers are being ended, so they are not ended twice while they shut down.
    @ObservationIgnored var endingServers: Set<String> = []
    /// Simulators on their way down, so none is asked twice and its row can say so.
    public internal(set) var shuttingDown: Set<String> = []
    /// How a simulator is shut down; a test puts its own in.
    @ObservationIgnored var shutSimulator: @Sendable (String) -> Bool = Simulators.shutDown
    /// Something that went wrong with an action; stays until the next one.
    public var notice: String?
    /// Two or three words confirming what just happened; leaves by itself.
    public private(set) var toast: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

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

    public enum Page: Sendable { case overview, processes, activity, rules, disk, ask }
    public var page = Page.overview
    /// The list of everything running: which rows, in what order, and the one that is open.
    public var runningFilter = RunningFilter.all
    public var runningSort = RunningSort.memory
    public var openItem: String?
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
    /// The question before the daily clean is switched on.
    public var confirmingAutoClean = false
    /// When the daily clean last ran, and what it freed.
    public internal(set) var lastAutoClean: Date? = UserDefaults.standard.object(forKey: "lastAutoClean") as? Date {
        didSet { UserDefaults.standard.set(lastAutoClean, forKey: "lastAutoClean") }
    }
    public internal(set) var lastAutoCleanBytes = UInt64(max(0, UserDefaults.standard.integer(forKey: "lastAutoCleanBytes"))) {
        didSet { UserDefaults.standard.set(Int(clamping: lastAutoCleanBytes), forKey: "lastAutoCleanBytes") }
    }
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
    /// When the Mac became hot, or nil while it is not.
    public internal(set) var hotSince: Date?
    /// Watts minute by minute over the last hour, oldest first.
    public internal(set) var hour: [PowerPoint] = []
    /// How hot today has been.
    public internal(set) var heatToday: HeatDay?
    /// Today's slow moments, oldest first.
    public internal(set) var moments: [SlowMoment] = []
    /// What Headroom did today: builds held, pauses, disk freed.
    public internal(set) var tally = DayTally()
    /// Everything Headroom did today and yesterday, oldest first.
    public internal(set) var activity: [HistoryEvent] = []
    @ObservationIgnored var recent: [Snapshot] = []
    @ObservationIgnored var notificationAction: SuggestedAction?
    @ObservationIgnored var notifiedSlowdown: Date?
    @ObservationIgnored var notificationHandler: NotificationHandler?

    /// New versions of Headroom; nil in a build made from source. The logic is in Updates.swift.
    public var updates: Updates?
    @ObservationIgnored var menuIsOpen = false
    @ObservationIgnored var menuClosedAt: Date?

    private let monitor: Monitor
    private var loop: Task<Void, Never>?
    private let historyLength = 200
    /// The last ten minutes of samples, oldest first.
    public private(set) var systemHistory: [SystemStats] = []
    private var lastAutoExplain: Date?
    private var lastAutoFindings: Set<String> = []
    /// What Claude's diagnosis acts on; it is dropped once one of these is gone.
    private var diagnosisTargets: Set<String> = []
    @ObservationIgnored let isBundled = Bundle.main.bundleIdentifier != nil
    /// Set only by a test that hands in processes it started itself, so the freezing can be tried for real.
    @ObservationIgnored var actsInTests = false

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
            _ = try HookInstaller.install(cli: path, timeout: settings.maxWaitSeconds + 60)
            show(toast: "Gate added")
        } catch {
            notice = "Couldn’t change Claude Code’s settings: \(error.localizedDescription)"
        }
        refreshHookStatus()
    }

    public func uninstallHook() {
        _ = try? HookInstaller.uninstall()
        refreshHookStatus()
        show(toast: "Gate removed")
    }

    public func start(interval: Duration = .seconds(3)) {
        guard loop == nil else { return }
        // Whatever an earlier run left frozen when it crashed or was killed runs again.
        if isBundled {
            PausedLedger.recover()
            PausedLedger.recover(from: PausedLedger.slowedFile) { _ in ProcessControl.fullSpeedEverywhere() }
        }
        startNotifications()
        noteUpdate()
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
        if settings.gateEnabled { gateState = BuildGate.readState() }
        systemHistory.append(s)
        if systemHistory.count > historyLength { systemHistory.removeFirst(systemHistory.count - historyLength) }
        // Forget pauses for processes that are gone.
        paused = paused.filter { _, pids in pids.contains(where: ProcessControl.isAlive) }
        pausedSince = pausedSince.filter { paused[$0.key] != nil }
        considerRelief(next)
        considerCooling(next)
        considerServers(next)
        considerSimulators(next)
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
        trackHeat(next)
        considerAutoExplain(next)
        considerDiskScan(next)
        considerAutoClean()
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
    func setDemoGate(empty: Bool = false) {
        hookInstalled = true
        guard !empty else { return gateState = BuildGate.State() }
        gateState = BuildGate.State(waiting: [
            BuildGate.Ticket(pid: 1, since: Date().addingTimeInterval(-190), cwd: "/w/feat/export", command: "swift build",
                             build: "swift build", title: "my-app · feat/export", reason: "2 of 2 build slots are in use"),
            BuildGate.Ticket(pid: 2, since: Date().addingTimeInterval(-40), cwd: "/w/fix/tabs", command: "npm run build",
                             build: "npm run build", title: "website · fix/tabs", reason: "1 other build is queued first"),
        ])
    }

    /// Whether Headroom keeps its hands off a project, and the switch for it.
    public func leavesAlone(_ project: String) -> Bool { settings.leavesAlone(project) }

    public func leaveAlone(_ project: String, _ alone: Bool = true) {
        settings.leaveAlone(project, alone)
        if alone {
            // What it is holding of that project right now goes free with the rule.
            for hold in relief.holds where HeadroomSettings.project(in: hold.title) == project { letGo(hold.id) }
            for one in cooling.slowed where HeadroomSettings.project(in: one.title) == project { fullSpeed(one.id) }
            show(toast: "Leaving \(project) alone")
        }
    }

    /// The projects with something running, for picking one to leave alone.
    public var projects: [String] {
        var seen: [String] = []
        for workload in snapshot?.workloads ?? [] where !seen.contains(workload.project) { seen.append(workload.project) }
        return seen.sorted()
    }

    /// Lets a waiting build start now, whatever else is running. Its hook notices within a few seconds.
    public func letThrough(_ ticket: BuildGate.Ticket) {
        guard !onlyWatches else { return }
        do {
            try BuildGate.letThrough(ticket.id)
            show(toast: "Starting \(ticket.name)")
        } catch {
            notice = "Couldn’t reach the build gate."
        }
    }

    /// For screenshots and previews: something paused 40 seconds ago, without touching a process.
    func setDemoPaused(_ id: String) {
        paused[id] = []
        pausedSince[id] = (snapshot?.system.timestamp ?? Date()).addingTimeInterval(-40)
    }

    /// For screenshots and previews.
    func setDiagnosis(_ diagnosis: Diagnosis) {
        self.diagnosis = diagnosis
        if let snapshot {
            diagnosisActions = diagnosis.validated(against: snapshot)
            diagnosisTargets = diagnosis.targets(in: snapshot)
        }
    }

    public func isPaused(_ cause: Cause) -> Bool { paused[cause.id] != nil }

    /// Shows a toast for two seconds; a new one replaces the old.
    public func show(toast text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// What the paused notice says: the one thing by name, or how many. Pauses the menu already shows
    /// as rows with their own Resume are left out.
    public func pausedSummary(besides shown: Set<String> = []) -> String? {
        let ids = paused.keys.filter { !shown.contains($0) }
        guard !ids.isEmpty else { return nil }
        if ids.count == 1, let title = snapshot?.cause(ids[0])?.title ?? snapshot?.workload(ids[0])?.title { return "\(title) paused" }
        return "\(ids.count) things paused"
    }

    public func resumePaused() {
        // What Headroom froze and a person resumed is left alone for a while.
        for hold in relief.holds { letGo(hold.id) }
        resumeAllPaused()
        show(toast: "Resumed")
        Task { await refresh() }
    }

    public func perform(_ action: SuggestedAction) {
        let cause = action.causeID.flatMap { snapshot?.cause($0) }
        notice = nil
        switch action.kind {
        case .pause:
            guard let cause else { return }
            let failed = ProcessControl.pause(cause.pids)
            paused[cause.id] = cause.pids
            // The paused notice says it worked; only a failure needs words.
            if !failed.isEmpty { notice = "Couldn’t pause \(failed.count) of \(cause.pids.count) processes." }
        case .resume:
            let pids = cause.map { Array(Set($0.pids).union(paused[$0.id] ?? [])) } ?? action.causeID.flatMap { paused[$0] } ?? []
            ProcessControl.resume(pids)
            if let id = action.causeID { paused[id] = nil }
            show(toast: "\(cause?.title ?? "Processes") resumed")
        case .terminate:
            guard let cause else { return }
            if let id = action.causeID { paused[id] = nil }
            Task { await ProcessControl.terminate(cause.pids) }
            show(toast: "Ending \(cause.title)")
        case .killProcess:
            guard let pid = action.pid else { return }
            Task { await ProcessControl.terminate([pid], grace: 2) }
            show(toast: "Ending process")
        case .quitApp:
            guard let cause, let app = NSRunningApplication(processIdentifier: cause.anchorPID) else { return }
            if app.terminate() {
                show(toast: "Quitting \(cause.title)")
            } else {
                notice = "\(cause.title) didn’t quit."
            }
        case .revealInFinder:
            guard let root = cause?.repo?.root ?? cause?.appPath else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)])
        }
        Task { await refresh() }
    }

    public func resumeAllPaused() {
        let now = Date()
        for hold in relief.letGoAll() { release(hold, at: now, wait: true) }
        holds = []
        for pids in paused.values { ProcessControl.resume(pids) }
        paused.removeAll()
        pausedSince.removeAll()
    }
}
