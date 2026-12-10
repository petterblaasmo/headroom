import Foundation
import Testing
@testable import HeadroomCore

private let gb: UInt64 = 1_073_741_824

private func cause(_ id: String, _ kind: CauseKind, _ title: String, _ memory: UInt64, repo: RepoInfo? = nil, agent: Int32? = nil,
                   pid: Int32 = 1, ports: [Int] = [], clients: Int = 0, age: TimeInterval = 0, quiet: TimeInterval = 0) -> Cause {
    Cause(id: id, kind: kind, title: title, detail: "", anchorPID: pid, pids: [pid], repo: repo, agentName: nil, appPath: nil,
          footprint: memory, cpuPercent: 0, diskWritePerSec: 0, agentPID: agent, ports: ports, clients: clients, age: age, quietFor: quiet)
}

private func snapshot(_ causes: [Cause], used: UInt64 = 20 * gb, hosts: [String] = [], idle: TimeInterval = 0) -> Snapshot {
    let system = SystemStats(timestamp: Date(), cores: 8, physicalMemory: 24 * gb, usedMemory: used, appMemory: 0, wiredMemory: 0,
                             compressedMemory: 0, cachedFiles: 0, freeMemoryPercent: 50, pressure: .normal, swapUsed: 0, swapTotal: 0,
                             swapInPerSec: 0, swapOutPerSec: 0, cpuUser: 0, cpuSystem: 0, loadAverage: 1, diskReadPerSec: 0,
                             diskWritePerSec: 0, diskWrittenSinceBoot: 0, uptime: 1, diskFree: 1, diskTotal: 2)
    var snapshot = Snapshot(system: system, causes: causes, findings: [], topProcesses: [], agentHostIDs: hosts)
    for index in snapshot.workloads.indices where snapshot.workloads[index].agentIDs.isEmpty { snapshot.workloads[index].quietFor = idle }
    return snapshot
}

private func repo(_ name: String) -> RepoInfo { RepoInfo(root: "/w/\(name)", project: name, branch: nil, isWorktree: false) }

@Test func suggestsWhatGivesMemoryBackSurestAndBiggestFirst() {
    let day: TimeInterval = 86_400
    let all = snapshot([
        cause("app:/Applications/Draw.app", .app, "Draw", 8 * gb, age: 3 * day),
        cause("app:/Applications/Host.app", .app, "Host", 6 * gb, age: 3 * day),
        cause("app:/Applications/New.app", .app, "New", 6 * gb, age: 3_600),
        cause("app:/Applications/Small.app", .app, "Small", gb, age: 9 * day),
        cause("sim:LEFT", .simulator, "iPhone simulator", 3 * gb, age: 2 * day, quiet: 7_200),
        cause("sim:USED", .simulator, "iPad simulator", 3 * gb, clients: 1, age: day),
        cause("server:/w/site", .server, "Dev server", 2 * gb, repo: repo("site"), pid: 20, ports: [3000]),
        cause("server:/w/shop", .server, "Dev server", 2 * gb, repo: repo("shop"), pid: 21, ports: [3001]),
    ], hosts: ["app:/Applications/Host.app"], idle: 7_200)
    let suggestions = all.suggestions(limit: 5)
    #expect(suggestions.map(\.id) == ["servers", "sim:LEFT", "app:/Applications/Draw.app"])
    #expect(suggestions[0].title == "2 idle dev servers")
    #expect(suggestions[0].line == "Nothing connected for 2 h")
    #expect(suggestions[0].bytes == 4 * gb)
    #expect(Set(suggestions[0].subjects) == ["work:/w/site", "work:/w/shop"])
    #expect(suggestions[1].line == "Unused for 2 h · booted 2 d 0 h ago")
    #expect(suggestions[2].line == "Open for 3 d 0 h · a restart starts it fresh")
    #expect(suggestions.map(\.freesAll) == [true, true, false])
    #expect(all.suggestions(limit: 1).map(\.id) == ["servers"])
}

@Test func nothingIsSuggestedWhileEverythingIsInUse() {
    let all = snapshot([
        cause("app:/Applications/Draw.app", .app, "Draw", 2 * gb, age: 9 * 86_400),
        cause("sim:USED", .simulator, "iPad simulator", 3 * gb, clients: 1),
        cause("server:/w/site", .server, "Dev server", 2 * gb, repo: repo("site"), pid: 20, ports: [3000], clients: 2),
    ])
    #expect(all.suggestions().isEmpty)
}

@Test func memoryIsCountedInAFewGroupsAndEverythingElse() {
    let app = repo("my-app")
    let all = snapshot([
        cause("agent:10", .agent, "Claude agent", gb, repo: app, agent: 10, pid: 10),
        cause("build:11", .build, "Swift build", 4 * gb, repo: app, agent: 10, pid: 11),
        cause("agent:12", .agent, "Claude agent", gb, repo: repo("other"), agent: 12, pid: 12),
        cause("server:/w/site", .server, "Dev server", gb / 2, repo: repo("site"), pid: 20),
        cause("sim:A", .simulator, "iPhone simulator", 3 * gb),
        cause("sim:B", .simulator, "iPad simulator", 2 * gb),
        cause("app:/Applications/Draw.app", .app, "Draw", 7 * gb),
        cause("app:/Applications/Notes.app", .app, "Notes", gb),
        cause("proc:helper", .other, "helper", gb / 2),
        cause("proc:WindowServer", .system, "WindowServer", gb),
    ], used: 23 * gb)
    let groups = all.memoryGroups(limit: 3)
    #expect(groups.map(\.title) == ["Draw", "2 agents and their builds", "2 iOS simulators", "3 smaller, and macOS"])
    #expect(groups.map(\.bytes) == [7 * gb, 6 * gb, 5 * gb, 5 * gb])
    #expect(groups.map(\.filter) == [.apps, .agents, .apps, .all])
    // Twenty-one gigabytes are claimed and twenty-three in use: the rest holds the two the kernel has.
    #expect(groups.reduce(0) { $0 + $1.bytes } == 23 * gb)
}
