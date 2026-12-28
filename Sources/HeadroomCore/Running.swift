import Foundation

/// One of the processes behind a cause, for looking inside it.
public struct ProcessPart: Codable, Sendable, Hashable, Identifiable {
    public var pid: Int32
    public var name: String
    public var footprint: UInt64
    public var cpuPercent: Double

    public init(pid: Int32, name: String, footprint: UInt64, cpuPercent: Double = 0) {
        self.pid = pid
        self.name = name
        self.footprint = footprint
        self.cpuPercent = cpuPercent
    }

    public var id: Int32 { pid }
}

/// A row in the list of everything running: an agent's or a checkout's work, a simulator, an app, or a
/// process that belongs to none of them.
public struct RunningItem: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable { case work, simulator, app, process, system }

    /// The workload's or the cause's own id.
    public var id: String
    public var kind: Kind
    public var title: String
    public var line: String
    public var footprint: UInt64
    public var cpuPercent: Double
    public var watts: Double
    public var processes: Int
    /// Whether it has a dev server running.
    public var serves: Bool
    /// Whether dev servers are all it is: a checkout with no agent and no build in it.
    public var serverOnly: Bool
    /// Its heaviest processes.
    public var parts: [ProcessPart]
}

/// Which rows of the list to show.
public enum RunningFilter: String, Sendable, CaseIterable {
    case all, agents, servers, apps, system

    public var name: String {
        switch self {
        case .all: "All"
        case .agents: "Agents"
        case .servers: "Servers"
        case .apps: "Apps"
        case .system: "System"
        }
    }

    func holds(_ item: RunningItem) -> Bool {
        switch self {
        case .all: true
        case .agents: item.kind == .work && !item.serverOnly
        case .servers: item.serves
        case .apps: item.kind == .app || item.kind == .simulator
        case .system: item.kind == .process || item.kind == .system
        }
    }
}

public enum RunningSort: Sendable {
    case memory, cpu, watts
}

extension Snapshot {
    /// Everything running, as the rows a person would name, heaviest or busiest first.
    public func running(_ filter: RunningFilter = .all, by sort: RunningSort = .memory) -> [RunningItem] {
        var items = workloads.map { workload in
            let causes = workload.causeIDs.compactMap(cause)
            let parts = causes.flatMap(\.parts).sorted { ($0.footprint, $0.pid) > ($1.footprint, $1.pid) }.prefix(6)
            // A checkout with nothing but servers is listed by what they are doing; an agent's by what it runs.
            let alone = workload.agentIDs.isEmpty && workload.buildIDs.isEmpty && workload.checkIDs.isEmpty && !workload.serverIDs.isEmpty
            return RunningItem(id: workload.id, kind: .work, title: workload.title,
                               line: alone ? workload.serverLine : workload.summary(), footprint: workload.footprint,
                               cpuPercent: workload.cpuPercent, watts: workload.watts, processes: causes.reduce(0) { $0 + $1.processCount },
                               serves: !workload.serverIDs.isEmpty, serverOnly: alone, parts: Array(parts))
        }
        let working = Set(workloads.flatMap(\.causeIDs))
        for cause in causes where !working.contains(cause.id) {
            let kind: RunningItem.Kind
            var line = cause.detail
            switch cause.kind {
            case .simulator:
                kind = .simulator
                line = cause.simulatorLine
            case .app: kind = .app
            case .system: kind = .system
            default: kind = .process
            }
            items.append(RunningItem(id: cause.id, kind: kind, title: cause.title, line: line, footprint: cause.footprint,
                                     cpuPercent: cause.cpuPercent, watts: cause.watts, processes: cause.processCount, serves: false, serverOnly: false,
                                     parts: cause.parts))
        }
        return items.filter(filter.holds).sorted { one, other in
            switch sort {
            case .memory: (one.footprint, one.id) > (other.footprint, other.id)
            case .watts: (one.watts, one.id) > (other.watts, other.id)
            case .cpu: (one.cpuPercent, one.id) > (other.cpuPercent, other.id)
            }
        }
    }
}
