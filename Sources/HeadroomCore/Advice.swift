import Foundation

/// One thing worth doing to get memory back, and what it gives.
public struct Suggestion: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Shut down a simulator nobody uses.
        case simulator
        /// End dev servers nothing is connected to.
        case servers
        /// Close test browsers nothing happens in any more.
        case browsers
        /// Restart an app that has grown large over days.
        case app
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var line: String
    public var bytes: UInt64
    /// The causes or workloads it is about.
    public var subjects: [String]

    /// Whether doing it gives all of `bytes` back. A restarted app takes some of it again.
    public var freesAll: Bool { kind != .app }
}

/// A row of who holds the memory: all the agents, all the simulators, one app, or everything else.
public struct MemoryGroup: Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var bytes: UInt64
    /// The rows of the list of everything running that it stands for.
    public var filter: RunningFilter
}

extension Snapshot {
    /// An app this large, as a share of the Mac's memory, is worth restarting once it has been open for hours:
    /// what it holds by then is mostly what it has gathered, not what it needs.
    public static let largeAppShare = 0.15
    public static let largeAppAge: TimeInterval = 6 * 3_600

    /// What is worth doing right now, the surest and biggest first: what gives all its memory back comes
    /// before a restart, which gives back only what the app had gathered.
    public func suggestions(limit: Int = 3) -> [Suggestion] {
        var sure = unusedSimulators().map {
            Suggestion(id: $0.id, kind: .simulator, title: $0.title, line: $0.simulatorLine, bytes: $0.footprint, subjects: [$0.id])
        }
        let idle = workloads.filter { !$0.leftoverIDs.isEmpty }
        if let first = idle.first {
            let quiet = Format.minutes(idle.map(\.quietFor).min() ?? 0)
            let bytes = idle.flatMap(\.leftoverIDs).reduce(UInt64(0)) { $0 + (cause($1)?.footprint ?? 0) }
            sure.append(Suggestion(id: "servers", kind: .servers,
                                   title: idle.count == 1 ? "Idle dev server" : "\(idle.count) idle dev servers",
                                   line: idle.count == 1 ? "Unused for \(quiet) · \(first.title)" : "Nothing connected for \(quiet)",
                                   bytes: bytes, subjects: idle.map(\.id)))
        }
        let browsers = unusedBrowsers()
        if !browsers.isEmpty {
            sure.append(Suggestion(id: "browsers", kind: .browsers,
                                   title: browsers.count == 1 ? "Unused test browser" : "\(browsers.count) unused test browsers",
                                   line: "Nothing done \(browsers.count == 1 ? "in it" : "in them") for \(Format.minutes(browsers.map(\.quietFor).min() ?? 0))",
                                   bytes: browsers.reduce(0) { $0 + $1.footprint }, subjects: browsers.map(\.id)))
        }
        let large = UInt64(Double(system.physicalMemory) * Self.largeAppShare)
        let apps = causes.filter {
            $0.kind == .app && $0.footprint >= large && $0.age >= Self.largeAppAge && !agentHostIDs.contains($0.id)
        }.map {
            Suggestion(id: $0.id, kind: .app, title: $0.title, line: "Open for \(Format.duration($0.age)) · a restart starts it fresh",
                       bytes: $0.footprint, subjects: [$0.id])
        }
        func heaviest(_ one: Suggestion, _ other: Suggestion) -> Bool { (one.bytes, one.id) > (other.bytes, other.id) }
        return Array((sure.sorted(by: heaviest) + apps.sorted(by: heaviest)).prefix(limit))
    }

    /// Who holds the memory, in at most `limit` rows and one more for everything else. Agents count
    /// together, and so do dev servers and simulators: one by one they are too many to read.
    public func memoryGroups(limit: Int = 4) -> [MemoryGroup] {
        func count(_ number: Int, _ one: String, _ many: String) -> String { number == 1 ? one : "\(number) \(many)" }
        var groups: [MemoryGroup] = []
        let rows = running()
        let work = rows.filter { $0.kind == .work && !$0.serverOnly }
        if !work.isEmpty {
            let agents = workloads.reduce(0) { $0 + $1.agentIDs.count }
            let builds = workloads.contains { !$0.buildIDs.isEmpty }
            let title = agents == 0 ? "Builds" : count(agents, "1 agent", "agents") + (builds ? agents == 1 ? " and its builds" : " and their builds" : "")
            groups.append(MemoryGroup(id: "agents", title: title, bytes: work.reduce(0) { $0 + $1.footprint }, filter: .agents))
        }
        let servers = rows.filter(\.serverOnly)
        if !servers.isEmpty {
            groups.append(MemoryGroup(id: "servers", title: count(servers.count, "1 dev server", "dev servers"),
                                      bytes: servers.reduce(0) { $0 + $1.footprint }, filter: .servers))
        }
        let simulators = rows.filter { $0.kind == .simulator }
        if let first = simulators.first {
            groups.append(MemoryGroup(id: "simulators", title: simulators.count == 1 ? first.title : "\(simulators.count) iOS simulators",
                                      bytes: simulators.reduce(0) { $0 + $1.footprint }, filter: .apps))
        }
        groups += rows.filter { $0.kind == .app }.map { MemoryGroup(id: $0.id, title: $0.title, bytes: $0.footprint, filter: .apps) }
        groups.sort { ($0.bytes, $0.id) > ($1.bytes, $1.id) }

        let named = Array(groups.prefix(limit))
        let smaller = groups.dropFirst(limit)
        let loose = rows.filter { $0.kind == .process || $0.kind == .system }
        // What is in use beyond every process's footprint is the kernel's own.
        let claimed = causes.reduce(UInt64(0)) { $0 + $1.footprint }
        let kernel = system.usedMemory > claimed ? system.usedMemory - claimed : 0
        let bytes = smaller.reduce(0) { $0 + $1.bytes } + loose.reduce(0) { $0 + $1.footprint } + kernel
        guard bytes > 0 else { return named }
        let things = smaller.count + loose.filter { $0.kind == .process }.count
        return named + [MemoryGroup(id: "rest", title: things == 0 ? "macOS" : "\(things) smaller, and macOS", bytes: bytes, filter: .all)]
    }
}
