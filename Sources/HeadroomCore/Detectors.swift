import Foundation

public struct Thresholds: Codable, Sendable {
    public var swapRateWarning: Double = 10 * 1_048_576
    public var swapRateCritical: Double = 50 * 1_048_576
    public var swapFractionWarning: Double = 0.7
    public var maxConcurrentBuilds: Int = 2
    public var runawayCPUPercent: Double = 50
    public var runawayLifetimeCPU: Double = 0.4
    public var runawayMinAge: TimeInterval = 3_600
    public var diskFreeWarning: Double = 0.15
    public var diskFreeCritical: Double = 0.07
    public var writesPerDayWarning: Double = 300 * 1_000_000_000
    public var hogFraction: Double = 0.3

    public init() {}
}

/// Deterministic rules. These decide *that* something is wrong; the AI layer explains *why* and what to do.
public enum Detectors {
    public static func findings(system: SystemStats, causes: [Cause], processes: [ProcessSample],
                                thresholds: Thresholds = Thresholds()) -> [Finding] {
        var findings: [Finding] = []
        let causeByPID = Dictionary(causes.flatMap { cause in cause.pids.map { ($0, cause) } }, uniquingKeysWith: { a, _ in a })
        let builds = causes.filter { $0.kind == .build && ($0.cpuPercent > 5 || $0.footprint > 200 * 1_048_576) }

        // Memory pressure and swapping.
        let swapping = system.swapPerSec >= thresholds.swapRateWarning
        if system.pressure != .normal || swapping {
            let severity: Severity = system.pressure == .critical || system.swapPerSec >= thresholds.swapRateCritical
                ? .critical : .warning
            let title = swapping ? "Swapping to disk at \(Format.rate(system.swapPerSec))" : "Memory is running low"
            var detail = "\(Format.bytes(system.usedMemory)) of \(Format.bytes(system.physicalMemory)) used, "
                + "\(Format.bytes(system.compressedMemory)) compressed, swap \(Format.bytes(system.swapUsed)) of \(Format.bytes(system.swapTotal))."
            if system.cpuSystem > 0.3 {
                detail += " The kernel is using \(Format.percent(system.cpuSystem)) of the CPU moving memory around."
            }
            // Never suggest quitting the app that hosts coding agents (T3 Code, a terminal): that kills their work.
            let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
            let hostIDs = Set(causes.filter { $0.kind == .agent }.compactMap { agent in
                byPID[agent.anchorPID].flatMap { causeByPID[$0.ppid]?.id }
            })
            let heaviest = causes.filter { $0.isControllable && !hostIDs.contains($0.id) }.prefix(3)
            // When builds are the problem, the build-storm finding carries the actions.
            let actions = builds.count >= thresholds.maxConcurrentBuilds ? [] : heaviest.prefix(1).flatMap { pauseOrQuit($0) }
            findings.append(Finding(id: "memory", severity: severity, title: title, detail: detail,
                                    causeIDs: heaviest.map(\.id), actions: actions))
        } else if system.swapFraction >= thresholds.swapFractionWarning {
            findings.append(Finding(id: "swap-full", severity: .info,
                                    title: "Swap is \(Format.percent(system.swapFraction)) full",
                                    detail: "Memory was short earlier. Things are calm now, but the next spike will hit disk."))
        }

        // Several heavy builds at once: the usual cause of thrashing with parallel coding agents.
        if builds.count >= thresholds.maxConcurrentBuilds {
            let total = builds.reduce(UInt64(0)) { $0 + $1.footprint }
            let fromAgents = builds.filter { $0.agentName != nil }.count
            let severity: Severity = builds.count > thresholds.maxConcurrentBuilds || system.pressure != .normal ? .critical : .warning
            let who = fromAgents > 0 ? " \(fromAgents) were started by coding agents." : ""
            // Suggest pausing the youngest builds and letting the oldest finish.
            let pausable = builds.sorted { $0.anchorPID > $1.anchorPID }.prefix(builds.count - 1)
            findings.append(Finding(
                id: "build-storm", severity: severity,
                title: "\(builds.count) builds running at once",
                detail: "They use \(Format.bytes(total)) together.\(who) Each one compiles with every core, so they fight over memory.",
                causeIDs: builds.map(\.id),
                actions: pausable.map { SuggestedAction(kind: .pause, causeID: $0.id, label: pauseLabel($0)) }
            ))
        }

        // A process that has been burning CPU for a long time without being a build.
        for process in processes where process.uid == Sys.currentUID
            && process.cpuPercent >= thresholds.runawayCPUPercent
            && process.age >= thresholds.runawayMinAge
            && process.lifetimeCPU >= thresholds.runawayLifetimeCPU {
            guard let cause = causeByPID[process.pid], cause.kind == .app || cause.kind == .other else { continue }
            let what = describe(process, in: cause)
            var actions = [SuggestedAction(kind: .killProcess, causeID: cause.id, pid: process.pid, label: "Kill this process")]
            if cause.kind == .app { actions.append(SuggestedAction(kind: .quitApp, causeID: cause.id, label: "Quit \(cause.title)")) }
            findings.append(Finding(
                id: "runaway-\(process.pid)", severity: .warning,
                title: "\(what) is stuck at \(Format.cpu(process.cpuPercent)) CPU",
                detail: "It has used \(Format.duration(process.cpuTime)) of CPU time in \(Format.duration(process.age)) (pid \(process.pid)).",
                causeIDs: [cause.id], actions: actions
            ))
        }

        // One thing holding a large share of RAM.
        if let hog = causes.first(where: { $0.isControllable && Double($0.footprint) >= thresholds.hogFraction * Double(system.physicalMemory) }),
           !findings.contains(where: { $0.causeIDs.contains(hog.id) && $0.id != "memory" }) {
            findings.append(Finding(id: "hog-\(hog.id)", severity: system.pressure == .normal ? .info : .warning,
                                    title: "\(hog.title) holds \(Format.bytes(hog.footprint))",
                                    detail: "That is \(Format.percent(Double(hog.footprint) / Double(system.physicalMemory))) of RAM. \(hog.detail)",
                                    causeIDs: [hog.id], actions: pauseOrQuit(hog)))
        }

        // Disk space.
        if system.diskTotal > 0 && system.diskFreeFraction < thresholds.diskFreeWarning {
            let severity: Severity = system.diskFreeFraction < thresholds.diskFreeCritical ? .critical : .warning
            findings.append(Finding(id: "disk-space", severity: severity,
                                    title: "Only \(Format.bytes(system.diskFree)) disk space left",
                                    detail: "\(Format.percent(system.diskFreeFraction)) free. macOS slows down and swap can fail when the disk fills up."))
        }

        // SSD wear: swap storms write terabytes.
        if system.writtenPerDay >= thresholds.writesPerDayWarning {
            findings.append(Finding(id: "ssd-wear", severity: .warning,
                                    title: "\(Format.bytes(UInt64(system.writtenPerDay))) a day written to the SSD",
                                    detail: "\(Format.bytes(system.diskWrittenSinceBoot)) since boot \(Format.duration(system.uptime)) ago. Heavy swapping wears the SSD."))
        }

        return findings.sorted { $0.severity > $1.severity }
    }

    /// Names helper processes by the app they work for, since "com.apple.WebKit.Networking" alone means nothing.
    static func describe(_ process: ProcessSample, in cause: Cause) -> String {
        let name = process.displayName
        guard cause.kind == .app, !name.hasPrefix(cause.title) else { return name }
        if name.contains("WebKit.WebContent") { return "A web page in \(cause.title)" }
        if name.contains("WebKit.Networking") { return "\(cause.title)'s network process" }
        if name.contains("WebKit.GPU") { return "\(cause.title)'s graphics process" }
        return "\(name) (\(cause.title))"
    }

    static func pauseLabel(_ build: Cause) -> String {
        guard let branch = build.repo?.shortName else { return "Pause \(build.title)" }
        return build.title.contains("index") ? "Pause indexing (\(branch))" : "Pause \(branch)"
    }

    static func pauseOrQuit(_ cause: Cause) -> [SuggestedAction] {
        switch cause.kind {
        case .build, .languageServer, .agent:
            [SuggestedAction(kind: .pause, causeID: cause.id, label: "Pause \(cause.title)")]
        case .app:
            [SuggestedAction(kind: .quitApp, causeID: cause.id, label: "Quit \(cause.title)")]
        case .other:
            [SuggestedAction(kind: .terminate, causeID: cause.id, label: "End \(cause.title)")]
        case .system:
            []
        }
    }
}
