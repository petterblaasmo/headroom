import Foundation
import Testing
@testable import HeadroomCore

private let gb: UInt64 = 1_073_741_824

@Suite struct MemoryPictureTests {
    func app(_ name: String, _ memory: UInt64) -> Cause {
        Cause(id: "app:\(name)", kind: .app, title: name, detail: "", anchorPID: 1, pids: [1], repo: nil, agentName: nil,
              appPath: "/Applications/\(name).app", footprint: memory, cpuPercent: 0, diskWritePerSec: 0)
    }

    func snapshot(used: UInt64, causes: [Cause]) -> Snapshot {
        var system = stats()
        system.usedMemory = used
        return Snapshot(system: system, causes: causes, findings: [], topProcesses: [])
    }

    func work(_ id: String, in project: String, kind: CauseKind, _ memory: UInt64) -> Cause {
        Cause(id: id, kind: kind, title: "", detail: "", anchorPID: 1, pids: [1],
              repo: RepoInfo(root: "/w/\(project)", project: project, branch: "main", isWorktree: false), agentName: nil,
              appPath: nil, footprint: memory, cpuPercent: 0, diskWritePerSec: 0)
    }

    @Test func anAgentsWorkIsOneHolder() {
        let causes = [work("agent:1", in: "shop", kind: .agent, gb), work("build:2", in: "shop", kind: .build, 4 * gb),
                      work("browser:3", in: "shop", kind: .browser, gb), app("Notes", 5 * gb)]
        let breakdown = MemoryBreakdown(snapshot(used: 20 * gb, causes: causes))
        #expect(breakdown.holders.map(\.title) == ["shop · main", "Notes"])
        #expect(breakdown.holders[0].bytes == 6 * gb)
        #expect(breakdown.holders[0].workloads.first?.buildIDs == ["build:2"])
        #expect(breakdown.headroom == 4 * gb)
    }

    @Test func idleDevServersCountAsOneHolder() {
        let causes = ["blog", "docs", "shop"].map { work("server:/w/\($0)", in: $0, kind: .server, gb / 2) } + [app("Notes", 5 * gb)]
        var snapshot = snapshot(used: 20 * gb, causes: causes)
        // Too small to show one by one, and nothing says yet that they are idle.
        #expect(MemoryBreakdown(snapshot).holders.map(\.title) == ["Notes"])
        for index in snapshot.workloads.indices { snapshot.workloads[index].quietFor = 2 * 3_600 }
        let breakdown = MemoryBreakdown(snapshot)
        #expect(breakdown.holders.map(\.title) == ["Notes", "3 idle dev servers"])
        #expect(breakdown.holders[1].id == MemoryHolder.leftoversID)
        #expect(breakdown.holders[1].bytes == gb + gb / 2)
        #expect(breakdown.holders[1].workloads.count == 3)
    }

    @Test func sharesAddUpToUsedMemory() {
        let breakdown = MemoryBreakdown(snapshot(used: 12 * gb, causes: [app("Notes", 6 * gb), app("Maps", 3 * gb)]))
        #expect(breakdown.shares == [0.25, 0.125])
        #expect(abs(breakdown.restShare - 0.125) < 0.0001)
    }

    @Test func footprintsBeyondRAMAreScaledToFit() {
        // 36 GB of footprints on a 24 GB Mac: the rest is compressed or swapped out.
        let breakdown = MemoryBreakdown(snapshot(used: 24 * gb, causes: [app("Notes", 24 * gb), app("Maps", 12 * gb)]))
        #expect(abs(breakdown.shares.reduce(0, +) - 1) < 0.0001)
        #expect(abs(breakdown.shares[0] - 2 * breakdown.shares[1]) < 0.0001)
        #expect(breakdown.holders[0].bytes == 24 * gb)
    }

    @Test func sliversAndSystemProcessesFoldIntoTheRest() {
        let kernel = Cause(id: "proc:kernel_task", kind: .system, title: "kernel_task", detail: "macOS", anchorPID: 0, pids: [0],
                           repo: nil, agentName: nil, appPath: nil, footprint: 3 * gb, cpuPercent: 0, diskWritePerSec: 0)
        let breakdown = MemoryBreakdown(snapshot(used: 12 * gb, causes: [app("Notes", 6 * gb), kernel, app("Clock", gb / 2)]))
        #expect(breakdown.holders.map(\.title) == ["Notes"])
        #expect(breakdown.restBytes == 6 * gb)
    }

    @Test func dayLineKeepsPeaksAndBreaksWhereTheMacSlept() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func row(_ minute: Int, _ memory: Double) -> MinuteRow {
            MinuteRow(minute: start.addingTimeInterval(Double(minute) * 60), memoryUsed: memory, swapUsedGB: 0, swapMBps: 0,
                      cpuUser: 0, cpuKernel: 0, diskFreeGB: 0, diskIOMBps: 0, pressure: 0, builds: 0, findings: [], top: [])
        }
        let runs = DayLine.runs([row(0, 0.6), row(3, 0.9), row(4, 0.7), row(5, 0.65), row(60, 0.5)])
        #expect(runs.count == 2)
        #expect(runs[0] == [DayPoint(at: start, memoryUsed: 0.9), DayPoint(at: start.addingTimeInterval(300), memoryUsed: 0.65)])
        #expect(runs[1].map(\.memoryUsed) == [0.5])
    }
}
