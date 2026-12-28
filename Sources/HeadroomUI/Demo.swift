import Darwin
import Foundation
import HeadroomCore

/// A made-up snapshot shaped like the 2026-12-09 incident, for screenshots that must not show real
/// process, project or branch names.
public enum Demo {
    static let gb: UInt64 = 1_073_741_824

    public static func snapshot(at date: Date = Date()) -> Snapshot {
        let system = SystemStats(
            timestamp: date, cores: 18, physicalMemory: 24 * gb, usedMemory: 23 * gb, appMemory: 13 * gb,
            wiredMemory: 8 * gb + gb / 2, compressedMemory: 8 * gb + gb * 7 / 10, cachedFiles: gb / 2, freeMemoryPercent: 9,
            pressure: .critical, swapUsed: 12 * gb + gb / 5, swapTotal: 13 * gb + gb / 3,
            swapInPerSec: 190 * 1_048_576, swapOutPerSec: 210 * 1_048_576, cpuUser: 0.37, cpuSystem: 0.6, loadAverage: 70,
            diskReadPerSec: 300 * 1_048_576, diskWritePerSec: 180 * 1_048_576, diskWrittenSinceBoot: 4_100 * gb,
            uptime: 2 * 86_400 + 9_000, diskFree: 98 * gb, diskTotal: 926 * gb)

        func repo(_ branch: String) -> RepoInfo {
            RepoInfo(root: "/Users/you/.t3/worktrees/my-app/\(branch)", project: "my-app", branch: branch, isWorktree: true)
        }
        func build(_ pid: Int32, _ branch: String, _ memory: UInt64, agent: Bool = true) -> Cause {
            Cause(id: "build:\(pid)", kind: .build, title: "Swift build",
                  detail: "my-app · \(branch)" + (agent ? " · claude agent" : ""), anchorPID: pid,
                  pids: Array(pid...(pid + 14)), repo: repo(branch), agentName: agent ? "claude" : nil, appPath: nil,
                  footprint: memory, cpuPercent: 420, diskWritePerSec: 0,
                  parts: (0..<3).map { ProcessPart(pid: pid + 1 + Int32($0), name: "swift-frontend", footprint: memory / UInt64(4 + $0), cpuPercent: 98) })
        }
        func agent(_ pid: Int32, _ branch: String) -> Cause {
            Cause(id: "agent:\(pid)", kind: .agent, title: "Claude agent", detail: "my-app · \(branch)", anchorPID: pid,
                  pids: [pid], repo: repo(branch), agentName: "claude", appPath: nil, footprint: gb / 4, cpuPercent: 9,
                  diskWritePerSec: 0, agentPID: pid)
        }
        func browser(_ pid: Int32, _ branch: String) -> Cause {
            Cause(id: "browser:\(pid)", kind: .browser, title: "Test browser", detail: "my-app · \(branch) · claude agent",
                  anchorPID: pid, pids: [pid, pid + 1], repo: repo(branch), agentName: "claude", appPath: nil,
                  footprint: gb / 5, cpuPercent: 6, diskWritePerSec: 0)
        }
        // A dev server from an agent that finished hours ago.
        let website = Cause(id: "server:/Users/you/Sites/website", kind: .server, title: "Dev server", detail: "website · main",
                            anchorPID: 700, pids: [700, 701, 702],
                            repo: RepoInfo(root: "/Users/you/Sites/website", project: "website", branch: "main", isWorktree: false),
                            agentName: nil, appPath: nil, footprint: 2 * gb + gb / 10, cpuPercent: 0.2, diskWritePerSec: 0,
                            ports: [3000], age: 26 * 3_600)
        let mail = Cause(id: "app:/System/Applications/Mail.app", kind: .app, title: "Mail", detail: "5 processes",
                         anchorPID: 900, pids: [900, 901], repo: nil, agentName: nil, appPath: "/System/Applications/Mail.app",
                         footprint: gb + gb / 2, cpuPercent: 160, diskWritePerSec: 0)
        let causes = [
            build(100, "feat/search", 5 * gb),
            build(200, "feat/offline-sync", 4 * gb),
            build(300, "fix/login-redirect", 3 * gb + gb * 4 / 5),
            Cause(id: "build:400", kind: .build, title: "Swift index build", detail: "my-app · feat/search · by sourcekit-lsp",
                  anchorPID: 400, pids: Array(400...405), repo: repo("feat/search"), agentName: "claude", appPath: nil,
                  footprint: 3 * gb, cpuPercent: 300, diskWritePerSec: 0),
            agent(150, "feat/search"), agent(250, "feat/offline-sync"), agent(350, "fix/login-redirect"),
            browser(260, "feat/offline-sync"), browser(264, "feat/offline-sync"),
            browser(268, "feat/offline-sync"), browser(272, "feat/offline-sync"),
            website,
            // Booted for a test run two days ago and never shut down.
            Cause(id: "sim:DEMO", kind: .simulator, title: "iPhone 17 simulator", detail: "Notes open", anchorPID: 10_800,
                  pids: Array(10_800...10_980), repo: nil, agentName: nil, appPath: nil, footprint: 3 * gb + gb / 10, cpuPercent: 2,
                  diskWritePerSec: 0, age: 43 * 3_600, quietFor: 3 * 3_600),
            mail,
            Cause(id: "proc:WindowServer", kind: .system, title: "WindowServer", detail: "macOS", anchorPID: 168, pids: [168],
                  repo: nil, agentName: nil, appPath: nil, footprint: gb + gb / 3, cpuPercent: 23, diskWritePerSec: 0),
        ] + small()
        let page = ProcessSample(pid: 901, ppid: 1, uid: getuid(), execName: "com.apple.WebKit.WebContent",
                                 path: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent",
                                 responsiblePID: 900, footprint: gb, cpuPercent: 157, cpuTime: 123_400, age: 180_000)
        let findings = Detectors.findings(system: system, causes: causes, processes: [page])
        return drawing(44, 84, fan: 0.5, Snapshot(system: system, causes: causes, findings: findings, topProcesses: [page],
                                                  workloads: workloads(causes)))
    }

    /// Hands out watts by processor use, and leaves a fifth to macOS.
    static func drawing(_ watts: Double, _ celsius: Double, fan: Double, _ snapshot: Snapshot) -> Snapshot {
        var snapshot = snapshot
        (snapshot.system.watts, snapshot.system.temperature, snapshot.system.fan) = (watts, celsius, fan)
        let busy = snapshot.causes.filter { $0.kind != .system }.reduce(0) { $0 + $1.cpuPercent }
        for index in snapshot.causes.indices where snapshot.causes[index].kind != .system {
            snapshot.causes[index].watts = watts * 0.8 * snapshot.causes[index].cpuPercent / max(busy, 1)
        }
        snapshot.workloads = workloads(snapshot.causes)
        return snapshot
    }

    /// Three agents compiling with memory to spare: nothing lags, but the fans are up.
    public static func hotSnapshot(at date: Date = Date()) -> Snapshot {
        var snapshot = snapshot(at: date)
        snapshot.system.pressure = .normal
        snapshot.system.usedMemory = 17 * gb
        snapshot.system.swapInPerSec = 0
        snapshot.system.swapOutPerSec = 0
        snapshot.system.cpuUser = 0.78
        snapshot.system.cpuSystem = 0.08
        snapshot.causes.removeAll { $0.id == "build:400" || $0.id.hasSuffix("Mail.app") }
        for (id, cpu) in [("build:100", 640.0), ("build:200", 390), ("build:300", 170)] {
            if let index = snapshot.causes.firstIndex(where: { $0.id == id }) { snapshot.causes[index].cpuPercent = cpu }
        }
        snapshot.findings = Detectors.findings(system: snapshot.system, causes: snapshot.causes, processes: [])
        return drawing(52, 86, fan: 0.62, snapshot)
    }

    /// An hour of power, ending at `watts`: two builds in a calm hour, or a climb that has not stopped.
    static func hour(to watts: Double, end: Date = Date()) -> [PowerPoint] {
        (0..<60).map { minute in
            let left = Double(60 - minute)
            let wobble = sin(Double(minute) * 1.7) * 1.6 + sin(Double(minute) * 0.6) * 1.2
            let level = watts > 30 ? (left > 38 ? 16 : min(watts, 16 + (38 - left) * 2.6))
                : (20...27).contains(minute) ? 34 : (41...44).contains(minute) ? 27 : watts
            return PowerPoint(at: end.addingTimeInterval(-left * 60), watts: max(4, level + wobble))
        }
    }

    /// What every Mac has besides: a handful of small apps, and helpers and system processes by the dozen.
    static func small() -> [Cause] {
        func cause(_ id: String, _ kind: CauseKind, _ title: String, _ pid: Int32, _ memory: UInt64, path: String? = nil) -> Cause {
            Cause(id: id, kind: kind, title: title, detail: "", anchorPID: pid, pids: [pid], repo: nil, agentName: nil,
                  appPath: path, footprint: memory, cpuPercent: 0.5, diskWritePerSec: 0)
        }
        let apps: [(String, UInt64)] = [("Slack", gb * 7 / 10), ("Music", gb / 2), ("Notes", gb * 2 / 5), ("Calendar", gb * 3 / 10),
                                        ("Terminal", gb * 3 / 10), ("Preview", gb / 5)]
        return apps.enumerated().map { index, app in
            cause("app:/Applications/\(app.0).app", .app, app.0, Int32(1_000 + index), app.1, path: "/Applications/\(app.0).app")
        } + (0..<40).map { cause("proc:helper-\($0)", .other, "helper", Int32(2_000 + $0), gb * 3 / 100) }
            + (0..<30).map { cause("proc:daemon-\($0)", .system, "daemon", Int32(3_000 + $0), gb / 40) }
    }

    /// The paused demo freezes this one.
    static let pausedWorkload = "work:/Users/you/.t3/worktrees/my-app/fix/login-redirect"

    /// What a monitor would have worked out after watching for a while: the agents busy, the dev server idle for two hours.
    static func workloads(_ causes: [Cause]) -> [Workload] {
        Workloads.group(causes).map { workload in
            var workload = workload
            if workload.agentIDs.isEmpty { workload.quietFor = 2 * 3_600 }
            return workload
        }
    }

    /// The same Mac an hour later: one app open, memory to spare.
    public static func calmSnapshot(at date: Date = Date()) -> Snapshot {
        var snapshot = snapshot(at: date)
        snapshot.system.pressure = .normal
        snapshot.system.usedMemory = 14 * gb
        snapshot.system.swapUsed = 3 * gb
        snapshot.system.swapInPerSec = 0
        snapshot.system.swapOutPerSec = 0
        snapshot.system.cpuUser = 0.12
        snapshot.system.cpuSystem = 0.05
        func app(_ name: String, _ pid: Int32, _ memory: UInt64) -> Cause {
            Cause(id: "app:/Applications/\(name).app", kind: .app, title: name, detail: "", anchorPID: pid, pids: [pid], repo: nil,
                  agentName: nil, appPath: "/Applications/\(name).app", footprint: memory, cpuPercent: 4, diskWritePerSec: 0)
        }
        // Each agent has left a dev server up in its checkout: small one by one, and used a moment ago.
        let servers = snapshot.causes.filter { $0.kind == .agent }.enumerated().map { index, agent in
            Cause(id: "server:\(agent.repo?.root ?? agent.id)", kind: .server, title: "Dev server", detail: agent.detail,
                  anchorPID: Int32(800 + index * 10), pids: [Int32(800 + index * 10)], repo: agent.repo, agentName: "claude",
                  appPath: nil, footprint: gb * 2 / 5, cpuPercent: 1, diskWritePerSec: 0, agentPID: agent.anchorPID,
                  ports: [3001 + index], clients: index == 1 ? 0 : 1 + index, age: Double(40 + index * 95) * 60)
        }
        snapshot.causes = [app("Xcode", 500, 4 * gb + gb * 3 / 5), app("Safari", 600, 2 * gb + gb * 3 / 5)]
            + snapshot.causes.filter { $0.kind != .build && $0.kind != .browser } + servers
        snapshot.findings = Detectors.findings(system: snapshot.system, causes: snapshot.causes, processes: [])
        return drawing(11, 47, fan: 0, snapshot)
    }

    /// Two short slowdowns earlier today.
    public static func moments(now: Date = Date()) -> [SlowMoment] {
        [
            SlowMoment(start: now.addingTimeInterval(-5 * 3_600), end: now.addingTimeInterval(-5 * 3_600 + 2 * 60), ongoing: false,
                       cause: "Figma holds 7.6 GB", reason: "A 7.6 GB Figma file pushed memory into swap"),
            SlowMoment(start: now.addingTimeInterval(-100 * 60), end: now.addingTimeInterval(-98 * 60), ongoing: false,
                       cause: "4 builds running at once",
                       reason: "Four Swift builds of my-app filled memory until two of them were paused"),
        ]
    }

    /// A made-up day in which Headroom did its work.
    public static let tally = DayTally(buildsHeld: 14, heldSeconds: 21 * 60, pauses: 6, pausedSeconds: 9 * 60,
                                       freedBytes: 21 * gb)

    /// Plausible recent history, a minute of it slow.
    public static func history(count: Int = 60, end: Date = Date()) -> [(Date, SystemStats)] {
        (0..<count).map { index in
            let date = end.addingTimeInterval(Double(index - count) * 3)
            var stats = snapshot(at: date).system
            let ramp = Double(index) / Double(count)
            let wobble = sin(Double(index) / 4) * 0.08
            stats.usedMemory = UInt64(Double(stats.physicalMemory) * min(0.99, 0.7 + ramp * 0.28 + wobble / 4))
            stats.swapInPerSec *= max(0.05, ramp + wobble)
            stats.swapOutPerSec *= max(0.05, ramp + wobble)
            stats.cpuUser = 0.25 + ramp * 0.12 + wobble / 2
            stats.cpuSystem = 0.1 + ramp * 0.5
            stats.diskReadPerSec *= max(0.05, ramp + wobble)
            stats.diskWritePerSec *= max(0.05, ramp - wobble)
            return (date, stats)
        }
    }
}

extension Demo {
    public static let diagnosis = Diagnosis(
        headline: "Three agent builds plus an index build are filling RAM and swapping",
        explanation: "Four Swift builds for my-app use 17 GB together on a 24 GB Mac, so macOS compresses memory and swaps "
            + "400 MB/s to disk, with 60% of the CPU spent moving pages. Pausing two builds frees enough memory for the "
            + "others to finish. Mail has a separate problem: one page has been spinning for two days.",
        actions: [
            DiagnosisAction(kind: "pause", causeID: "build:300", pid: 0, label: "Pause fix/login-redirect",
                            why: "Youngest full build; resume it after the others finish."),
            DiagnosisAction(kind: "pause", causeID: "build:400", pid: 0, label: "Pause indexing",
                            why: "Index builds can wait."),
            DiagnosisAction(kind: "killProcess", causeID: "app:/System/Applications/Mail.app", pid: 901,
                            label: "Kill stuck Mail page", why: "It has used 34 hours of CPU."),
        ],
        prevention: [
            "Let Headroom's build gate allow 2 builds at a time.",
            "Remove .build folders in finished worktrees (about 60 GB).",
        ],
        generatedAt: Date().addingTimeInterval(-40),
        backend: "demo"
    )
}

extension Demo {
    /// A made-up disk scan for screenshots.
    public static func diskReport(now: Date = Date()) -> DiskReport {
        let home = "/Users/you"
        func days(_ value: Double) -> Date { now.addingTimeInterval(-value * 86_400) }
        func worktree(_ branch: String, _ gb: Double, _ saved: String, _ idle: Double, _ age: String) -> CleanupItem {
            let path = "\(home)/.t3/worktrees/my-app/\(branch.replacingOccurrences(of: "/", with: "-"))"
            return CleanupItem(id: "worktree:\(path)", kind: .worktree, title: "my-app · \(branch)",
                               detail: "\(saved) · last used \(age)", path: path, bytes: UInt64(gb * Double(Demo.gb)),
                               safety: .safe, reason: "\(saved). No uncommitted changes; the branch and its commits stay in the repo.",
                               lastUsed: days(idle), steps: [])
        }
        func item(_ id: String, _ kind: CleanupKind, _ title: String, _ detail: String, _ gb: Double,
                  _ safety: CleanupSafety, _ reason: String, _ idle: Double) -> CleanupItem {
            CleanupItem(id: id, kind: kind, title: title, detail: detail, path: "\(home)/\(id)",
                        bytes: UInt64(gb * Double(Demo.gb)), safety: safety, reason: reason, lastUsed: days(idle), steps: [])
        }
        let items = [
            worktree("feat/search", 4.1, "PR #41 merged", 9, "9 days ago"),
            worktree("fix/login-redirect", 3.8, "PR #38 merged", 21, "3 weeks ago"),
            worktree("feat/onboarding", 2.9, "Already in the main branch", 12, "12 days ago"),
            item("derived", .xcode, "Xcode DerivedData", "6 projects", 7.2, .safe,
                 "Build products and indexes. Xcode rebuilds them on the next build.", 5),
            item("offline", .buildOutput, "my-app · feat/offline-sync", ".build 2.2 GB · last used 4 days ago", 2.2, .safe,
                 "PR #44 is still open, so the worktree stays. Build output only; the next build recreates it.", 4),
            item("swiftpm", .cache, "SwiftPM cache", "~/Library/Caches/org.swift.swiftpm", 1.3, .safe,
                 "Downloads that fill up again when needed.", 2),
            item("sim", .simulator, "iPhone 17 Pro (iOS 26.1)", "Erase · last used 5 weeks ago", 6.1, .check,
                 "Erasing removes the apps and data on this simulator. The simulator itself stays.", 35),
            item("main", .buildOutput, "my-app · main", ".build 1.8 GB · last used yesterday", 1.8, .check,
                 "Main checkout. Build output only; the next build recreates it.", 1.2),
            item("playwright", .cache, "Playwright browsers", "~/Library/Caches/ms-playwright", 0.9, .check,
                 "Browsers for automated tests, downloaded again (about 1 GB) the next time a test needs them.", 30),
            item("export", .buildOutput, "my-app · feat/export", ".build 2.4 GB · last used just now", 2.4, .keep,
                 "A running process is working in this folder.", 0),
        ]
        return DiskReport(scannedAt: now.addingTimeInterval(-120), duration: 48, freeBytes: 98 * gb, totalBytes: 926 * gb,
                          checkouts: 64, items: items)
    }

    public static func cleanupAdvice(for report: DiskReport) -> CleanupAdvice {
        let ids = report.items.map(\.id)
        return CleanupAdvice(
            headline: "About 18 GB can go now, most of it in three finished worktrees",
            explanation: "Every agent worktree builds its own copy of my-app, and the copies stay after the PR merges. "
                + "Three worktrees are merged and idle, and DerivedData holds old Xcode builds.",
            picks: [
                .init(id: ids[1], why: "merged 3 weeks ago"),
                .init(id: ids[2], why: "already in main"),
                .init(id: ids[0], why: "merged, idle 9 days"),
                .init(id: ids[3], why: "Xcode rebuilds it"),
            ],
            cautions: ["Remove worktrees when their PR merges and this won't pile up again."],
            generatedAt: Date().addingTimeInterval(-30), backend: "demo")
    }
}

extension AppModel {
    /// Loads the demo snapshot instead of measuring the real machine: short of memory, `hot` with memory
    /// to spare, or `calm` an hour later.
    public func loadDemo(calm: Bool = false, hot: Bool = false, paused: Bool = false, update: Bool = false) {
        updates = Updates(isAutomatic: true, setAutomatic: { _ in }, check: {}, restart: {})
        if update { updates?.waiting = .downloaded("1.3.0") }
        recordsHistory = false
        moments = Demo.moments()
        tally = Demo.tally
        activity = Demo.activity()
        hour = Demo.hour(to: calm ? 11 : hot ? 52 : 44)
        heatToday = HeatDay(hour.map {
            MinuteRow(minute: $0.at, memoryUsed: 0.6, swapUsedGB: 0, swapMBps: 0, cpuUser: 0.3, cpuKernel: 0.1, diskFreeGB: 98, diskIOMBps: 0,
                      pressure: 0, builds: 0, findings: [], top: [], watts: $0.watts, temperature: $0.watts > 40 ? 85 : 55)
        })
        if hot {
            for second in stride(from: -30.0, through: 0, by: 3) { apply(Demo.hotSnapshot(at: Date().addingTimeInterval(second))) }
            slowed = zip(heatSources, Cooling.Part.allCases).map {
                Cooling.Slowed(id: $0.id, title: $0.title, pids: [], since: Date().addingTimeInterval(-70), part: $1)
            }
        } else if calm {
            apply(Demo.calmSnapshot())
        } else {
            for (_, stats) in Demo.history() {
                var snapshot = Demo.snapshot(at: stats.timestamp)
                snapshot.system = stats
                apply(snapshot)
            }
            apply(Demo.snapshot())
            slowSince = Date().addingTimeInterval(-4 * 60)
            setDiagnosis(Demo.diagnosis)
            if paused {
                // As if Headroom had stepped in 40 seconds ago.
                setDemoPaused(Demo.pausedWorkload)
                holds = [Relief.Hold(id: Demo.pausedWorkload, title: "my-app · fix/login-redirect", parts: "build", pids: [],
                                     bytes: 3 * Demo.gb + Demo.gb * 4 / 5, since: Date().addingTimeInterval(-40))]
            }
        }
        setDemoGate(empty: calm)
        let report = Demo.diskReport()
        let advice = Demo.cleanupAdvice(for: report)
        setDemoDisk(report, advice: advice, selection: Set(advice.picks.map(\.id)))
        askTurns = [AskTurn(question: "Why was it so slow around two?", answer: AskAnswer(
            answer: "From 13:52 to 14:20 four Swift builds of my-app ran at once and pushed memory to 99%, so macOS swapped "
                + "up to 400 MB/s and spent 60% of the CPU moving pages. It eased at 14:21 when feat/search finished. "
                + "With the build gate at 2 slots, two of them would have waited instead.",
            followUps: ["Has this happened before this week?", "Which branch builds the most?"]))]
    }
}

extension Demo {
    /// A day and a half of what Headroom did.
    static func activity() -> [HistoryEvent] {
        let now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        return [
            HistoryEvent(at: ago(26 * 60), kind: .freed, subject: "12 finished worktrees, 9 build folders", bytes: 21 * gb),
            HistoryEvent(at: ago(25 * 60), kind: .hold, subject: "website · fix/tabs", seconds: 95, note: "2 of 2 build slots are in use"),
            HistoryEvent(at: ago(310), kind: .hold, subject: "my-app · feat/export", seconds: 200, note: "2 of 2 build slots are in use"),
            HistoryEvent(at: ago(302), kind: .pause, subject: "my-app · feat/search", seconds: 180, bytes: 8 * gb, note: "memory was short"),
            HistoryEvent(at: ago(95), kind: .hold, subject: "my-app · fix/login-redirect", seconds: 480,
                         note: "2 of 2 build slots are in use, then told to try again"),
            HistoryEvent(at: ago(40), kind: .hold, subject: "website · main", seconds: 64, note: "let through by you"),
            HistoryEvent(at: ago(12), kind: .pause, subject: "my-app · feat/offline-sync", seconds: 75, bytes: 5 * gb, note: "memory was short"),
        ]
    }
}
