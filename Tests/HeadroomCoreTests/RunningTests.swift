import Foundation
import Testing
@testable import HeadroomCore

private let gb: UInt64 = 1_073_741_824

private func cause(_ id: String, _ kind: CauseKind, _ title: String, _ memory: UInt64, cpu: Double = 0, repo: RepoInfo? = nil,
                   agent: Int32? = nil, pid: Int32 = 1, parts: [ProcessPart] = []) -> Cause {
    Cause(id: id, kind: kind, title: title, detail: "", anchorPID: pid, pids: [pid], repo: repo, agentName: nil, appPath: nil,
          footprint: memory, cpuPercent: cpu, diskWritePerSec: 0, agentPID: agent, parts: parts)
}

private func snapshot(_ causes: [Cause]) -> Snapshot {
    let system = SystemStats(timestamp: Date(), cores: 8, physicalMemory: 24 * gb, usedMemory: 12 * gb, appMemory: 0, wiredMemory: 0,
                             compressedMemory: 0, cachedFiles: 0, freeMemoryPercent: 50, pressure: .normal, swapUsed: 0, swapTotal: 0,
                             swapInPerSec: 0, swapOutPerSec: 0, cpuUser: 0, cpuSystem: 0, loadAverage: 1, diskReadPerSec: 0,
                             diskWritePerSec: 0, diskWrittenSinceBoot: 0, uptime: 1, diskFree: 1, diskTotal: 2)
    return Snapshot(system: system, causes: causes, findings: [], topProcesses: [])
}

private let app = RepoInfo(root: "/w/my-app", project: "my-app", branch: nil, isWorktree: false)
private let site = RepoInfo(root: "/w/site", project: "site", branch: nil, isWorktree: false)

private func everything() -> Snapshot {
    snapshot([
        cause("agent:10", .agent, "Claude agent", gb, cpu: 5, repo: app, agent: 10, pid: 10),
        cause("build:11", .build, "Swift build", 4 * gb, cpu: 300, repo: app, agent: 10, pid: 11,
              parts: [ProcessPart(pid: 12, name: "swift-frontend", footprint: 3 * gb)]),
        cause("server:/w/site", .server, "Dev server", 2 * gb, repo: site, pid: 20),
        cause("sim:ABC", .simulator, "iPhone simulator", 3 * gb, cpu: 2, pid: 30),
        cause("app:/Applications/Notes.app", .app, "Notes", 6 * gb, cpu: 1, pid: 40),
        cause("proc:helper", .other, "helper", gb / 2, cpu: 40, pid: 50),
        cause("proc:WindowServer", .system, "WindowServer", gb, cpu: 20, pid: 60),
    ])
}

@Test func everythingRunningIsOneRowPerThingAPersonWouldName() {
    let rows = everything().running()
    #expect(rows.map(\.title) == ["Notes", "my-app", "iPhone simulator", "site", "WindowServer", "helper"])
    #expect(rows.map(\.kind) == [.app, .work, .simulator, .work, .system, .process])
    let work = rows[1]
    #expect(work.footprint == 5 * gb)
    #expect(work.processes == 2)
    #expect(work.parts.map(\.name) == ["swift-frontend"])
}

@Test func theListCanBeNarrowedAndSortedByProcessor() {
    let all = everything()
    #expect(all.running(.agents).map(\.title) == ["my-app"])
    #expect(all.running(.servers).map(\.title) == ["site"])
    #expect(all.running(.apps).map(\.title) == ["Notes", "iPhone simulator"])
    #expect(all.running(.system).map(\.title) == ["WindowServer", "helper"])
    #expect(all.running(by: .cpu).prefix(3).map(\.title) == ["my-app", "helper", "WindowServer"])
}
