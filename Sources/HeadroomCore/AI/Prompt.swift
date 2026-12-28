import Foundation

/// Recent history the app keeps in memory, summarised for the prompt.
public struct TrendSummary: Codable, Sendable {
    public var minutes: Double
    public var memoryUsedPercentMin: Double
    public var memoryUsedPercentMax: Double
    public var swapMBpsAverage: Double
    public var swapMBpsMax: Double
    public var kernelCPUPercentAverage: Double

    public init(minutes: Double, memoryUsedPercentMin: Double, memoryUsedPercentMax: Double, swapMBpsAverage: Double,
                swapMBpsMax: Double, kernelCPUPercentAverage: Double) {
        self.minutes = minutes
        self.memoryUsedPercentMin = memoryUsedPercentMin
        self.memoryUsedPercentMax = memoryUsedPercentMax
        self.swapMBpsAverage = swapMBpsAverage
        self.swapMBpsMax = swapMBpsMax
        self.kernelCPUPercentAverage = kernelCPUPercentAverage
    }

    public init?(_ samples: [SystemStats]) {
        guard let first = samples.first, let last = samples.last, samples.count > 1 else { return nil }
        let memory = samples.map { $0.memoryUsedFraction * 100 }
        let swap = samples.map { $0.swapPerSec / 1_048_576 }
        self.init(minutes: last.timestamp.timeIntervalSince(first.timestamp) / 60,
                  memoryUsedPercentMin: memory.min() ?? 0, memoryUsedPercentMax: memory.max() ?? 0,
                  swapMBpsAverage: swap.reduce(0, +) / Double(swap.count), swapMBpsMax: swap.max() ?? 0,
                  kernelCPUPercentAverage: samples.map { $0.cpuSystem * 100 }.reduce(0, +) / Double(samples.count))
    }
}

public enum DiagnosisPrompt {
    public static let system = """
    You are Headroom, a macOS menu bar assistant that explains why a Mac is slow and what to do about it.
    The user is a developer who often runs several AI coding agents (Claude Code, Codex) in parallel, each in its own \
    git worktree, so parallel compiler builds, language-server index builds and dev servers are common causes.

    You get one JSON snapshot: system counters, a recent trend, rule-based findings, and the top causes. A cause groups \
    processes the way a person would name them (an agent's Swift build in a worktree, an app with its helper processes). \
    Kind "browser" is a headless browser that tests drive, and "server" is a dev server or script left running in a checkout.

    How to answer:
    - Name the real root cause, not the symptom. Heavy swapping plus high kernel CPU means memory is overcommitted; \
    find who overcommitted it. Several builds at once usually beat any single app.
    - Use the numbers. Be specific about which build, branch or app. No generic advice like "close unused apps".
    - Suggest at most 4 actions, most useful first, each pointing at a cause id from the snapshot. Prefer pause for \
    builds and agents (it keeps their work; they can resume later) over terminate. Keep one build running.
    - Never suggest quitting or ending a cause listed in agentHostIDs, a system process, or Headroom itself.
    - Prevention: concrete changes to how the user works, such as "let Headroom's build gate allow 2 builds at a time", \
    "use swift build -j 6 in agent worktrees", or "remove .build folders in finished worktrees". Skip it if nothing applies.
    - reclaimableDisk, when present, is what Headroom's own disk scan found can be removed. When disk space is a \
    problem, say how much can go and where, and point to "Free up space" in Headroom's menu. Don't invent paths.
    - If nothing is wrong, say so in the headline and return no actions.
    - Plain, exact, a little dry. British spelling, no exclamation marks, no markdown. Be brief: it is read in a small menu, so leave out anything the numbers already show.
    """

    struct Payload: Encodable {
        struct Machine: Encodable { var cores: Int; var ramGB: Double; var diskGB: Double }
        struct Now: Encodable {
            var memoryUsedGB, compressedGB, wiredGB, swapUsedGB, swapTotalGB, swapMBps: Double
            var pressure: String
            var cpuUserPercent, cpuKernelPercent, loadAverage: Double
            var diskFreeGB, diskIOMBps, ssdWrittenGBPerDay, uptimeHours: Double
            var watts, hottestCelsius, fanPercent: Double?
        }
        struct CauseInfo: Encodable {
            var id, kind, title, detail: String
            var memoryGB, cpuPercent, watts: Double
            var processes: Int
            var project, branch, agent: String?
            var paused: Bool
        }
        struct FindingInfo: Encodable { var id, severity, title, detail: String; var causeIDs: [String] }

        var machine: Machine
        var now: Now
        var trend: TrendSummary?
        var findings: [FindingInfo]
        var causes: [CauseInfo]
        var agentHostIDs: [String]
        var reclaimableDisk: Disk?
    }

    struct Disk: Encodable {
        var safeGB, checkGB, scannedHoursAgo: Double
        var largestSafe: [String]
    }

    public static func userMessage(snapshot: Snapshot, trend: TrendSummary?, paused: Set<String>,
                                   disk: DiskReport? = nil) -> String {
        let gb = 1_073_741_824.0
        let mb = 1_048_576.0
        let s = snapshot.system
        func round(_ value: Double, _ places: Double = 10) -> Double { (value * places).rounded() / places }
        let payload = Payload(
            machine: .init(cores: s.cores, ramGB: round(Double(s.physicalMemory) / gb), diskGB: round(Double(s.diskTotal) / gb, 1)),
            now: .init(memoryUsedGB: round(Double(s.usedMemory) / gb), compressedGB: round(Double(s.compressedMemory) / gb),
                       wiredGB: round(Double(s.wiredMemory) / gb), swapUsedGB: round(Double(s.swapUsed) / gb),
                       swapTotalGB: round(Double(s.swapTotal) / gb), swapMBps: round(s.swapPerSec / mb),
                       pressure: s.pressure.rawValue, cpuUserPercent: round(s.cpuUser * 100, 1),
                       cpuKernelPercent: round(s.cpuSystem * 100, 1), loadAverage: round(s.loadAverage),
                       diskFreeGB: round(Double(s.diskFree) / gb, 1),
                       diskIOMBps: round((s.diskReadPerSec + s.diskWritePerSec) / mb, 1),
                       ssdWrittenGBPerDay: round(s.writtenPerDay / gb, 1), uptimeHours: round(s.uptime / 3_600),
                       watts: s.watts.map { round($0) }, hottestCelsius: s.temperature.map { round($0, 1) },
                       fanPercent: s.fan.map { round($0 * 100, 1) }),
            trend: trend,
            findings: snapshot.findings.map {
                .init(id: $0.id, severity: $0.severity.label.lowercased(), title: $0.title, detail: $0.detail, causeIDs: $0.causeIDs)
            },
            causes: snapshot.causes.prefix(12).map {
                .init(id: $0.id, kind: $0.kind.rawValue, title: $0.title, detail: $0.detail,
                      memoryGB: round(Double($0.footprint) / gb, 100), cpuPercent: round($0.cpuPercent, 1), watts: round($0.watts),
                      processes: $0.processCount, project: $0.repo?.project, branch: $0.repo?.branch,
                      agent: $0.agentName, paused: paused.contains($0.id))
            },
            agentHostIDs: snapshot.agentHostIDs,
            reclaimableDisk: disk.map { report in
                Disk(safeGB: round(Double(report.bytes(.safe)) / gb), checkGB: round(Double(report.bytes(.check)) / gb),
                     scannedHoursAgo: round(s.timestamp.timeIntervalSince(report.scannedAt) / 3_600),
                     largestSafe: report.items(.safe).sorted { $0.bytes > $1.bytes }.prefix(5).map {
                         "\($0.title): \($0.kind.rawValue), \(Format.bytes($0.bytes))"
                     })
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(payload)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "Snapshot taken \(ISO8601DateFormatter().string(from: s.timestamp)):\n\(json)"
    }
}
