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
        #expect(MemoryBreakdown(snapshot).holders.map(\.title) == ["Notes", "Dev servers"])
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
        // The 3 GB in use that no process accounts for is the system's.
        #expect(abs(breakdown.system.share - 0.125) < 0.0001)
        #expect(breakdown.system.bytes == 3 * gb)
        #expect(breakdown.smallApps == MemoryRest())
        #expect(breakdown.squeezed == 0)
    }

    @Test func footprintsBeyondRAMAreScaledToFit() {
        // 36 GB of footprints on a 24 GB Mac: the rest is compressed or swapped out.
        let breakdown = MemoryBreakdown(snapshot(used: 24 * gb, causes: [app("Notes", 24 * gb), app("Maps", 12 * gb)]))
        #expect(abs(breakdown.shares.reduce(0, +) - 1) < 0.0001)
        #expect(abs(breakdown.shares[0] - 2 * breakdown.shares[1]) < 0.0001)
        #expect(breakdown.holders[0].bytes == 24 * gb)
        #expect(breakdown.squeezed == 12 * gb)
    }

    func system(_ name: String, _ memory: UInt64) -> Cause {
        Cause(id: "proc:\(name)", kind: .system, title: name, detail: "macOS", anchorPID: 0, pids: [0], repo: nil, agentName: nil,
              appPath: nil, footprint: memory, cpuPercent: 0, diskWritePerSec: 0)
    }

    @Test func smallAppsAndTheSystemAreCountedApart() {
        let helper = Cause(id: "proc:helper", kind: .other, title: "helper", detail: "", anchorPID: 2, pids: [2], repo: nil,
                           agentName: nil, appPath: nil, footprint: gb / 4, cpuPercent: 0, diskWritePerSec: 0)
        let causes = [app("Notes", 6 * gb), system("WindowServer", 3 * gb), app("Clock", gb / 2), app("Maps", gb / 4), helper]
        let breakdown = MemoryBreakdown(snapshot(used: 12 * gb, causes: causes))
        #expect(breakdown.holders.map(\.title) == ["Notes"])
        #expect(breakdown.smallApps == MemoryRest(bytes: gb, share: 1.0 / 24, apps: 2, processes: 1))
        // Its own processes, and the 2 GB in use that nothing else accounts for.
        #expect(breakdown.system.bytes == 5 * gb)
        #expect(breakdown.system.processes == 1)
    }

    @Test func theRowsAccountForAllTheMemoryInUse() {
        // 30 GB of footprints with 20 GB in use: 10 GB of it is compressed or swapped out.
        let causes = [work("agent:1", in: "shop", kind: .agent, gb), work("build:2", in: "shop", kind: .build, 9 * gb),
                      work("server:/w/blog", in: "blog", kind: .server, gb / 2), work("server:/w/docs", in: "docs", kind: .server, gb / 2),
                      app("Notes", 12 * gb), app("Clock", 3 * gb), app("Maps", gb), system("WindowServer", 3 * gb)]
        let breakdown = MemoryBreakdown(snapshot(used: 20 * gb, causes: causes))
        let rows = breakdown.holders.reduce(0) { $0 + $1.bytes } + breakdown.smallApps.bytes + breakdown.system.bytes
        #expect(rows - breakdown.squeezed == 20 * gb)
        #expect(breakdown.squeezed == 10 * gb)
        let shares = breakdown.shares.reduce(0, +) + breakdown.smallApps.share + breakdown.system.share
        #expect(abs(shares - 20.0 / 24) < 0.0001)
    }

    @Test func smallAgentsWorkIsOneHolderInsteadOfHidingAmongTheApps() {
        // Four checkouts under 1 GB each: none would get a row, together they hold more than Notes.
        var causes = ["blog", "docs", "shop"].map { work("server:/w/\($0)", in: $0, kind: .server, gb * 3 / 4) }
        causes += [work("agent:9", in: "api", kind: .agent, gb / 4), work("browser:8", in: "api", kind: .browser, gb / 2),
                   app("Notes", 2 * gb), app("Clock", gb / 2)]
        let breakdown = MemoryBreakdown(snapshot(used: 20 * gb, causes: causes))
        #expect(breakdown.holders.map(\.title) == ["Notes", "Agents and servers"])
        #expect(breakdown.holders[1].id == MemoryHolder.smallWorkID)
        #expect(breakdown.holders[1].bytes == 3 * gb)
        #expect(breakdown.holders[1].workloads.count == 4)
        #expect(breakdown.smallApps.apps == 1)
        #expect(breakdown.smallApps.workloads == 0)
    }

    @Test func smallWorkGivesWayToBiggerHoldersAndIsNamedAfterWhatItIs() {
        let agents = [work("agent:1", in: "shop", kind: .agent, 5 * gb), work("agent:2", in: "blog", kind: .agent, gb / 2),
                      work("agent:3", in: "docs", kind: .agent, gb / 2)]
        // Beside an agent with a row of its own, the small ones are the others.
        let few = MemoryBreakdown(snapshot(used: 20 * gb, causes: agents + [app("Notes", 4 * gb)]))
        #expect(few.holders.map(\.title) == ["shop · main", "Notes", "Other agents"])
        // With every row taken by something bigger, they are counted among the small things.
        let apps = [app("Notes", 4 * gb), app("Maps", 3 * gb), app("Clock", 2 * gb)]
        let full = MemoryBreakdown(snapshot(used: 20 * gb, causes: agents + apps))
        #expect(full.holders.map(\.title) == ["shop · main", "Notes", "Maps", "Clock"])
        #expect(full.smallApps.workloads == 2)
        #expect(full.smallApps.bytes == gb)
        // Bigger together than the smallest row, they take its place.
        let small = [work("agent:4", in: "api", kind: .agent, gb * 3 / 4), work("agent:5", in: "web", kind: .agent, gb * 3 / 4)]
        let pushed = MemoryBreakdown(snapshot(used: 20 * gb, causes: agents + small + apps))
        #expect(pushed.holders.map(\.title) == ["shop · main", "Notes", "Maps", "Other agents"])
        #expect(pushed.holders[3].bytes == 2 * gb + gb / 2)
        #expect(pushed.smallApps.apps == 1)
        // One small workload alone keeps its own name.
        let one = MemoryBreakdown(snapshot(used: 20 * gb, causes: [agents[0], agents[1], app("Notes", 4 * gb)]))
        #expect(one.holders.map(\.title) == ["shop · main", "Notes", "blog · main"])
    }
}
