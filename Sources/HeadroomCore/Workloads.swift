import Foundation

/// Everything one checkout or one agent session has running: the agent, its builds and test browsers, and the
/// dev servers left in the folder. This is what a person means by "the agent working on the mail app",
/// where the process table only says that the app hosting the agents holds 13 GB.
public struct Workload: Codable, Sendable, Identifiable, Equatable {
    /// CPU, in percent of one core, above which something here counts as in use.
    public static let busyCPU = 5.0
    /// How long servers must have sat unused before they are called leftovers, when all there is to go on
    /// is that they used no CPU.
    public static let leftoverAfter: TimeInterval = 3_600
    /// The same for servers whose ports can be seen: with nothing connected to them, nobody has a page of
    /// theirs open, and that takes less time to be sure of.
    public static let unopenedAfter: TimeInterval = 600

    public var id: String
    /// "my-app · feat/search", or the folder's name outside a repository.
    public var title: String
    /// "my-app".
    public var project: String
    public var footprint: UInt64
    public var cpuPercent: Double
    public var watts: Double
    public var agentIDs: [String]
    public var buildIDs: [String]
    /// Its test runs and type checks.
    public var checkIDs: [String]
    public var browserIDs: [String]
    public var serverIDs: [String]
    public var otherIDs: [String]
    /// Copies of an app its agent built and opened to try.
    public var testAppIDs: [String]
    /// The ports its servers listen on.
    public var ports: [Int]
    /// The connections open to those ports: browser tabs showing a page of theirs, and anything else talking to them.
    public var clients: Int
    /// How long its oldest server has been running.
    public var serverAge: TimeInterval
    /// Seconds since anything here last used the CPU or had a client, for as long as this monitor has been watching.
    public var quietFor: TimeInterval

    public init(id: String, title: String, project: String? = nil, footprint: UInt64, cpuPercent: Double,
                agentIDs: [String] = [], buildIDs: [String] = [], browserIDs: [String] = [], serverIDs: [String] = [],
                otherIDs: [String] = [], ports: [Int] = [], clients: Int = 0, serverAge: TimeInterval = 0, quietFor: TimeInterval = 0,
                watts: Double = 0, checkIDs: [String] = [], testAppIDs: [String] = []) {
        self.id = id
        self.title = title
        self.project = project ?? title
        self.footprint = footprint
        self.cpuPercent = cpuPercent
        self.watts = watts
        self.agentIDs = agentIDs
        self.buildIDs = buildIDs
        self.checkIDs = checkIDs
        self.testAppIDs = testAppIDs
        self.browserIDs = browserIDs
        self.serverIDs = serverIDs
        self.otherIDs = otherIDs
        self.ports = ports
        self.clients = clients
        self.serverAge = serverAge
        self.quietFor = quietFor
    }

    public var causeIDs: [String] { agentIDs + buildIDs + checkIDs + browserIDs + testAppIDs + serverIDs + otherIDs }
    /// Servers and browsers nothing is using, with no build going on beside them: nothing connected and no
    /// CPU used for ten minutes, or for an hour where the ports are not known.
    public var leftoverIDs: [String] {
        let enough = ports.isEmpty ? Self.leftoverAfter : Self.unopenedAfter
        guard !serverIDs.isEmpty, buildIDs.isEmpty, checkIDs.isEmpty, quietFor >= enough else { return [] }
        return serverIDs + browserIDs
    }
    /// What its servers are doing, for a list of servers: "Idle for 2 h · port 3000 · up 2 d 9 h". What
    /// matters comes first, since a narrow row cuts the end off.
    public var serverLine: String {
        let port = ports.isEmpty ? nil : (ports.count == 1 ? "port " : "ports ") + ports.map(String.init).joined(separator: ", ")
        let up = serverAge >= 60 ? "up \(Format.duration(serverAge))" : nil
        let use = clients > 0 ? "\(clients) connected" : quietFor >= 300 ? "idle for \(Format.minutes(quietFor))"
            : ports.isEmpty ? nil : "nothing connected"
        let line = [use, port, up].compactMap { $0 }.joined(separator: " · ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// Nothing but leftovers: no agent is around to miss them.
    public var isLeftover: Bool { agentIDs.isEmpty && !leftoverIDs.isEmpty }

    /// Whether the rule for unused servers may end its servers, given what T3 Code says of the threads here.
    /// A working thread keeps them, connected or not. Once every thread is settled, nobody is coming back for
    /// them, so they go as soon as nothing has been connected for a while, even with the agent's session still
    /// open. Otherwise only servers no agent sits beside go, and only after `after`.
    public func serversMayEnd(after: TimeInterval, threads: AgentThreads.Activity?) -> Bool {
        guard !ports.isEmpty else { return false }
        switch threads {
        case .working: return false
        case .settled: return !leftoverIDs.isEmpty
        default: return isLeftover && quietFor >= after
        }
    }

    private func count(_ ids: [String], _ one: String) -> String? {
        ids.isEmpty ? nil : ids.count == 1 ? one : "\(ids.count) \(one)s"
    }

    /// The builds and test browsers by number: "build, 4 test browsers".
    public var toolsLine: String {
        [count(buildIDs, "build"), count(browserIDs, "test browser")].compactMap { $0 }.joined(separator: ", ")
    }

    /// One line on what is going on: "Build, 4 test browsers", "Idle for 2 h · port 3000", "Paused 40 s ago · build".
    /// While it works, what it runs says so already; the state is only named when it is not the usual one.
    public func summary(pausedFor: TimeInterval? = nil) -> String {
        // An idle server is one to end, and its port is how a person knows which one it is.
        let idle = pausedFor == nil && quietFor >= 300
        let servers = idle && ports.count == 1 ? "port \(ports[0])" : count(serverIDs, "dev server") ?? ""
        let things = [toolsLine, count(checkIDs, "test run") ?? "", testAppIDs.count == 1 ? "test copy" : testAppIDs.isEmpty ? "" : "\(testAppIDs.count) test copies", servers].filter { !$0.isEmpty }.joined(separator: ", ")
        var state: String?
        if let pausedFor {
            state = pausedFor < 10 ? "Paused just now" : "Paused \(Format.duration(pausedFor)) ago"
        } else if quietFor >= 300 {
            state = "Idle for \(Format.minutes(quietFor))"
        } else if things.isEmpty {
            state = agentIDs.isEmpty ? "Running" : "Working"
        }
        let line = [state, things.isEmpty ? nil : things].compactMap { $0 }.joined(separator: " · ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }
}

public enum Workloads {
    static let kinds: Set<CauseKind> = [.agent, .build, .check, .languageServer, .browser, .server, .testApp]

    /// Gathers causes per checkout. What an agent started goes with the checkout the agent sits in,
    /// wherever its build happens to run.
    public static func group(_ causes: [Cause]) -> [Workload] {
        var home: [Int32: String] = [:]
        for cause in causes where cause.kind == .agent {
            home[cause.anchorPID] = cause.repo.map { "work:\($0.root)" } ?? "work:\(cause.id)"
        }
        var order: [String] = []
        var members: [String: [Cause]] = [:]
        for cause in causes where kinds.contains(cause.kind) {
            let key = cause.agentPID.flatMap { home[$0] } ?? cause.repo.map { "work:\($0.root)" } ?? "work:\(cause.id)"
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(cause)
        }
        return order.map { key in
            let group = members[key] ?? []
            func ids(_ kind: CauseKind) -> [String] { group.filter { $0.kind == kind }.map(\.id) }
            let repo = repo(key: key, group)
            let folder = group.filter { $0.kind != .testApp }.compactMap(\.directory).first.map { ($0 as NSString).lastPathComponent }
            let project = repo?.project ?? folder.flatMap { $0.isEmpty ? nil : $0 } ?? group.first?.title ?? "Work"
            let title = repo.map { $0.shortName == $0.project ? $0.project : "\($0.project) · \($0.shortName)" } ?? project
            return Workload(id: key, title: title, project: project,
                            footprint: group.reduce(0) { $0 + $1.footprint },
                            cpuPercent: group.reduce(0) { $0 + $1.cpuPercent },
                            agentIDs: ids(.agent), buildIDs: ids(.build), browserIDs: ids(.browser), serverIDs: ids(.server),
                            otherIDs: ids(.languageServer), ports: Set(group.flatMap(\.ports)).sorted(),
                            clients: group.reduce(0) { $0 + $1.clients }, serverAge: group.map(\.age).max() ?? 0,
                            watts: group.reduce(0) { $0 + $1.watts }, checkIDs: ids(.check), testAppIDs: ids(.testApp))
        }
        .sorted { ($0.footprint, $0.id) > ($1.footprint, $1.id) }
    }

    /// What to call several small workloads counted together: "Agents and servers", or "Other agents and
    /// servers" beside agents that have a row of their own.
    public static func title(of workloads: [Workload], besideOthers: Bool) -> String {
        let agents = workloads.contains { !$0.agentIDs.isEmpty }
        let servers = workloads.contains { !$0.serverIDs.isEmpty }
        let browsers = workloads.contains { !$0.browserIDs.isEmpty }
        let name = agents ? (servers ? "agents and servers" : "agents") : servers ? "dev servers" : browsers ? "test browsers" : "builds"
        let title = besideOthers ? "other \(name)" : name
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    /// What several workloads are, by number: "2 dev servers idle for 2 h, 4 agents, 1 build, 3 test browsers".
    /// The idle servers come first, since they are the ones there is something to do about.
    public static func summary(of workloads: [Workload]) -> String {
        func count(_ number: Int, _ one: String) -> String? {
            number == 0 ? nil : number == 1 ? "1 \(one)" : "\(number) \(one)s"
        }
        func total(_ ids: (Workload) -> [String]) -> Int { workloads.reduce(0) { $0 + ids($1).count } }
        let left = workloads.filter { !$0.leftoverIDs.isEmpty }
        let idle = left.reduce(0) { $0 + $1.serverIDs.count }
        var parts: [String] = []
        if let servers = count(idle, "dev server"), let quiet = left.map(\.quietFor).min() {
            parts.append("\(servers) idle for \(Format.minutes(quiet))")
        }
        parts += [count(total(\.agentIDs), "agent"), count(total(\.buildIDs), "build"),
                  count(total(\.serverIDs) - idle, "dev server"), count(total(\.browserIDs), "test browser")].compactMap { $0 }
        return parts.joined(separator: ", ")
    }

    /// Fills in how long each workload has been quiet, from when each was last seen busy: using the CPU, or
    /// with someone connected to its server. One that is new starts at zero, and `lastBusy` forgets the ones
    /// that are gone.
    public static func timed(_ workloads: [Workload], lastBusy: inout [String: Date], now: Date) -> [Workload] {
        var seen: [String: Date] = [:]
        let result = workloads.map { workload in
            var workload = workload
            let busy = workload.cpuPercent >= Workload.busyCPU || workload.clients > 0
            let since = busy ? now : lastBusy[workload.id] ?? now
            seen[workload.id] = since
            workload.quietFor = now.timeIntervalSince(since)
            return workload
        }
        lastBusy = seen
        return result
    }

    /// The checkout the group is keyed on; failing that, the one its agent or its biggest part works in.
    static func repo(key: String, _ group: [Cause]) -> RepoInfo? {
        let root = String(key.dropFirst("work:".count))
        return group.first { $0.repo?.root == root }?.repo ?? group.first { $0.kind == .agent }?.repo
            ?? group.max { $0.footprint < $1.footprint }?.repo
    }
}

public enum PauseScope: Sendable {
    /// Builds and test browsers: what Headroom freezes on its own.
    case tools
    /// Those, the commands the agent is running and its dev servers: what a person asks for with Pause.
    case everything
}

extension Snapshot {
    /// The processes to freeze for a pause of `workload`. Never the agent or its helpers, which would lose
    /// the session; and a dev server or a running command only when a person asks, because someone may have
    /// the server's page open and a command may not take kindly to standing still.
    public func pausable(_ workload: Workload, _ scope: PauseScope) -> [Int32] {
        var pids = (workload.buildIDs + workload.browserIDs).flatMap { cause($0)?.pids ?? [] }
        if scope == .everything {
            pids += workload.serverIDs.flatMap { cause($0)?.pids ?? [] }
            pids += workload.checkIDs.flatMap { cause($0)?.pids ?? [] }
            pids += workload.agentIDs.flatMap { cause($0)?.taskPIDs ?? [] }
        }
        return Array(Set(pids)).sorted()
    }

    /// The memory a workload's builds and test browsers hold.
    public func toolBytes(_ workload: Workload) -> UInt64 {
        (workload.buildIDs + workload.browserIDs).reduce(0) { $0 + (cause($1)?.footprint ?? 0) }
    }

    /// The processes of a workload's servers.
    public func servers(_ workload: Workload) -> [Int32] {
        workload.serverIDs.flatMap { cause($0)?.pids ?? [] }.sorted()
    }

    /// The memory a workload's servers hold.
    public func serverBytes(_ workload: Workload) -> UInt64 {
        workload.serverIDs.reduce(0) { $0 + (cause($1)?.footprint ?? 0) }
    }

    /// The processes behind a workload's leftovers.
    public func leftovers(_ workload: Workload) -> [Int32] {
        workload.leftoverIDs.flatMap { cause($0)?.pids ?? [] }.sorted()
    }
}
