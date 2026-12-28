import Foundation

public enum Severity: Int, Codable, Sendable, Comparable, CaseIterable {
    case ok, info, warning, critical

    public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .ok: "OK"
        case .info: "Info"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

public enum MemoryPressure: String, Codable, Sendable {
    case normal, warning, critical

    init(level: Int32) {
        switch level {
        case 4...: self = .critical
        case 2...: self = .warning
        default: self = .normal
        }
    }
}

public struct SystemStats: Codable, Sendable {
    public var timestamp: Date
    public var cores: Int
    public var physicalMemory: UInt64
    /// Activity Monitor's "Memory Used": app memory + wired + compressed.
    public var usedMemory: UInt64
    public var appMemory: UInt64
    public var wiredMemory: UInt64
    public var compressedMemory: UInt64
    public var cachedFiles: UInt64
    public var freeMemoryPercent: Int
    public var pressure: MemoryPressure
    public var swapUsed: UInt64
    public var swapTotal: UInt64
    public var swapInPerSec: Double
    public var swapOutPerSec: Double
    /// Fractions of all cores, 0...1.
    public var cpuUser: Double
    public var cpuSystem: Double
    public var loadAverage: Double
    public var diskReadPerSec: Double
    public var diskWritePerSec: Double
    public var diskWrittenSinceBoot: UInt64
    public var uptime: TimeInterval
    public var diskFree: UInt64
    public var diskTotal: UInt64
    /// What the sensors say; nil where the Mac has no such sensor, or nobody asked it.
    /// Watts the whole Mac draws right now, without what charges the battery.
    public var watts: Double?
    /// The hottest sensor on the chip, in °C.
    public var temperature: Double?
    /// The fastest fan, as a share of its top speed.
    public var fan: Double?

    public init(timestamp: Date, cores: Int, physicalMemory: UInt64, usedMemory: UInt64, appMemory: UInt64, wiredMemory: UInt64, compressedMemory: UInt64, cachedFiles: UInt64, freeMemoryPercent: Int, pressure: MemoryPressure, swapUsed: UInt64, swapTotal: UInt64, swapInPerSec: Double, swapOutPerSec: Double, cpuUser: Double, cpuSystem: Double, loadAverage: Double, diskReadPerSec: Double, diskWritePerSec: Double, diskWrittenSinceBoot: UInt64, uptime: TimeInterval, diskFree: UInt64, diskTotal: UInt64,
                watts: Double? = nil, temperature: Double? = nil, fan: Double? = nil) {
        self.timestamp = timestamp
        self.cores = cores
        self.physicalMemory = physicalMemory
        self.usedMemory = usedMemory
        self.appMemory = appMemory
        self.wiredMemory = wiredMemory
        self.compressedMemory = compressedMemory
        self.cachedFiles = cachedFiles
        self.freeMemoryPercent = freeMemoryPercent
        self.pressure = pressure
        self.swapUsed = swapUsed
        self.swapTotal = swapTotal
        self.swapInPerSec = swapInPerSec
        self.swapOutPerSec = swapOutPerSec
        self.cpuUser = cpuUser
        self.cpuSystem = cpuSystem
        self.loadAverage = loadAverage
        self.diskReadPerSec = diskReadPerSec
        self.diskWritePerSec = diskWritePerSec
        self.diskWrittenSinceBoot = diskWrittenSinceBoot
        self.uptime = uptime
        self.diskFree = diskFree
        self.diskTotal = diskTotal
        self.watts = watts
        self.temperature = temperature
        self.fan = fan
    }

    public var swapPerSec: Double { swapInPerSec + swapOutPerSec }
    public var swapFraction: Double { swapTotal == 0 ? 0 : Double(swapUsed) / Double(swapTotal) }
    public var diskFreeFraction: Double { diskTotal == 0 ? 1 : Double(diskFree) / Double(diskTotal) }
    public var memoryUsedFraction: Double { Double(usedMemory) / Double(max(physicalMemory, 1)) }
    public var writtenPerDay: Double { uptime < 600 ? 0 : Double(diskWrittenSinceBoot) / uptime * 86_400 }
}

public struct ProcessSample: Codable, Sendable, Identifiable, Hashable {
    public var pid: Int32
    public var ppid: Int32
    public var uid: UInt32
    /// Executable name as the kernel recorded it at exec (survives symlinks, e.g. `claude`).
    public var execName: String
    public var path: String
    public var responsiblePID: Int32
    public var args: [String]?
    public var cwd: String?
    public var footprint: UInt64
    /// 100 = one full core.
    public var cpuPercent: Double
    public var cpuTime: TimeInterval
    public var age: TimeInterval
    public var diskWritePerSec: Double
    /// Watts its share of the processor drew. Nothing for processes of other users, which macOS keeps to itself.
    public var watts: Double

    public var id: Int32 { pid }

    public init(pid: Int32, ppid: Int32, uid: UInt32 = 501, execName: String, path: String = "", responsiblePID: Int32? = nil,
                args: [String]? = nil, cwd: String? = nil, footprint: UInt64 = 0, cpuPercent: Double = 0,
                cpuTime: TimeInterval = 0, age: TimeInterval = 0, diskWritePerSec: Double = 0, watts: Double = 0) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.execName = execName
        self.path = path
        self.responsiblePID = responsiblePID ?? pid
        self.args = args
        self.cwd = cwd
        self.footprint = footprint
        self.cpuPercent = cpuPercent
        self.cpuTime = cpuTime
        self.age = age
        self.diskWritePerSec = diskWritePerSec
        self.watts = watts
    }

    public var displayName: String {
        let last = (path as NSString).lastPathComponent
        if !last.isEmpty, last.hasPrefix(execName) { return last }
        return execName.isEmpty ? last : execName
    }

    /// Share of its lifetime this process has spent on a CPU (1.0 = one core, nonstop).
    public var lifetimeCPU: Double { age < 1 ? 0 : cpuTime / age }
}

public struct RepoInfo: Codable, Sendable, Hashable {
    public var root: String
    public var project: String
    public var branch: String?
    public var isWorktree: Bool

    public init(root: String, project: String, branch: String?, isWorktree: Bool) {
        self.root = root
        self.project = project
        self.branch = branch
        self.isWorktree = isWorktree
    }

    public var shortName: String { branch ?? (root as NSString).lastPathComponent }
}

public enum CauseKind: String, Codable, Sendable {
    case build, languageServer, agent, app, system, other
    /// A test run or a type check: `jest`, `vitest`, `playwright test`, `tsc`. Short, frequent and on every core.
    case check
    /// A headless browser driven by tests or screenshots (Playwright, Puppeteer).
    case browser
    /// Dev servers and other scripts running in a checkout.
    case server
    /// A copy of an app that an agent built and opened to try, from a worktree or a temporary folder.
    case testApp
    /// A booted iOS simulator and everything that runs in it.
    case simulator
}

public struct Cause: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var kind: CauseKind
    public var title: String
    public var detail: String
    public var anchorPID: Int32
    public var pids: [Int32]
    public var repo: RepoInfo?
    public var agentName: String?
    /// The agent session this runs under, if any. Its builds, browsers and servers share it.
    public var agentPID: Int32?
    /// Where it works, when that is known.
    public var directory: String?
    /// For an agent: the processes of the commands it is running, as opposed to the agent and its helpers.
    public var taskPIDs: [Int32]
    /// The same by command: the shell each one runs in, and its processes.
    public var tasks: [Int32: [Int32]] = [:]
    public var appPath: String?
    public var footprint: UInt64
    public var cpuPercent: Double
    public var diskWritePerSec: Double
    /// For a server: the TCP ports it listens on.
    public var ports: [Int]
    /// For a server: the connections open to those ports right now. A page open in a browser holds one for
    /// as long as it is open, so none means nobody is looking at what it serves.
    /// For a simulator: the installed apps in use in it; an app that is open and does nothing is not.
    public var clients: Int
    /// For a server: how long it has been running, in seconds. For a simulator: since it was booted. For an
    /// app: since it was opened.
    public var age: TimeInterval
    /// Its heaviest processes, heaviest first.
    public var parts: [ProcessPart]
    /// For a simulator: seconds since an app in it last did anything, for as long as this monitor has watched.
    /// For a test browser: since it last did anything itself.
    public var quietFor: TimeInterval
    /// Watts its processes drew on the processor together.
    public var watts: Double
    /// For a build: the processes that only compile, which may be slowed. A test run keeps its tests out of it.
    public var compilingPIDs: [Int32]
    /// For a test run: it is for named files only.
    public var isNarrow: Bool

    public init(id: String, kind: CauseKind, title: String, detail: String, anchorPID: Int32, pids: [Int32], repo: RepoInfo?, agentName: String?, appPath: String?, footprint: UInt64, cpuPercent: Double, diskWritePerSec: Double,
                agentPID: Int32? = nil, directory: String? = nil, taskPIDs: [Int32] = [], ports: [Int] = [], clients: Int = 0, age: TimeInterval = 0, quietFor: TimeInterval = 0,
                parts: [ProcessPart] = [], watts: Double = 0, compilingPIDs: [Int32] = [], isNarrow: Bool = false) {
        self.parts = parts
        self.isNarrow = isNarrow
        self.compilingPIDs = compilingPIDs
        self.watts = watts
        self.quietFor = quietFor
        self.agentPID = agentPID
        self.directory = directory
        self.taskPIDs = taskPIDs
        self.ports = ports
        self.clients = clients
        self.age = age
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.anchorPID = anchorPID
        self.pids = pids
        self.repo = repo
        self.agentName = agentName
        self.appPath = appPath
        self.footprint = footprint
        self.cpuPercent = cpuPercent
        self.diskWritePerSec = diskWritePerSec
    }

    public var processCount: Int { pids.count }
    /// For a simulator: "Unused for 3 h · booted 2 d ago", or the apps open in it. What matters comes first,
    /// since a narrow row cuts the end off.
    public var simulatorLine: String {
        let use = clients == 0 && quietFor >= 60 ? "Unused for \(Format.minutes(quietFor))" : detail
        return [use, age >= 60 ? "booted \(Format.duration(age)) ago" : "just booted"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// For a simulator: the device's identifier, as `simctl` wants it.
    public var simulatorID: String? { kind == .simulator && id.hasPrefix("sim:") ? String(id.dropFirst(4)) : nil }
    /// Kernel and other users' processes can't be paused or killed from a user app.
    public var isControllable: Bool { kind != .system }
}

public enum ActionKind: String, Codable, Sendable, CaseIterable {
    case pause, resume, terminate, quitApp, killProcess, revealInFinder
}

public struct SuggestedAction: Codable, Sendable, Hashable, Identifiable {
    public var kind: ActionKind
    public var causeID: String?
    public var pid: Int32?
    public var label: String

    public init(kind: ActionKind, causeID: String? = nil, pid: Int32? = nil, label: String) {
        self.kind = kind
        self.causeID = causeID
        self.pid = pid
        self.label = label
    }

    public var id: String { "\(kind.rawValue)-\(causeID ?? "")-\(pid ?? 0)" }
}

public struct Finding: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var severity: Severity
    public var title: String
    public var detail: String
    public var causeIDs: [String]
    public var actions: [SuggestedAction]

    public init(id: String, severity: Severity, title: String, detail: String, causeIDs: [String] = [], actions: [SuggestedAction] = []) {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.causeIDs = causeIDs
        self.actions = actions
    }
}

public struct Snapshot: Codable, Sendable {
    public var system: SystemStats
    public var causes: [Cause]
    public var findings: [Finding]
    /// The heaviest processes, kept for drill-down and for the AI prompt.
    public var topProcesses: [ProcessSample]
    /// Apps hosting coding agents; never offered as something to quit.
    public var agentHostIDs: [String]
    /// The causes that are work in a checkout, gathered per checkout or agent session, heaviest first.
    public var workloads: [Workload]

    public init(system: SystemStats, causes: [Cause], findings: [Finding], topProcesses: [ProcessSample], agentHostIDs: [String] = [],
                workloads: [Workload]? = nil) {
        self.system = system
        self.causes = causes
        self.findings = findings
        self.topProcesses = topProcesses
        self.agentHostIDs = agentHostIDs
        self.workloads = workloads ?? Workloads.group(causes)
    }

    public var severity: Severity { findings.map(\.severity).max() ?? .ok }
    public var builds: [Cause] { causes.filter { $0.kind == .build } }
    /// The test runs and type checks over a whole project; one for a single file takes no slot.
    public var checks: [Cause] { causes.filter { $0.kind == .check && !$0.isNarrow } }

    public func cause(_ id: String) -> Cause? { causes.first { $0.id == id } }
    public func workload(_ id: String) -> Workload? { workloads.first { $0.id == id } }

    /// Test browsers nothing has happened in for at least `after` seconds, with no test run beside them.
    public func unusedBrowsers(after: TimeInterval = TestBrowsers.unusedAfter) -> [Cause] {
        let testing = Set(workloads.filter { !$0.checkIDs.isEmpty || !$0.buildIDs.isEmpty }.flatMap(\.browserIDs))
        return causes.filter { $0.kind == .browser && $0.quietFor >= after && !testing.contains($0.id) }
    }

    public var simulators: [Cause] { causes.filter { $0.kind == .simulator } }
    /// The simulators no app has done anything in for at least `after` seconds.
    public func unusedSimulators(after: TimeInterval = Simulators.unusedAfter) -> [Cause] {
        simulators.filter { $0.clients == 0 && $0.quietFor >= after }
    }
}
