import Foundation
import Testing
@testable import HeadroomCore

private let repo = RepoInfo(root: "/w", project: "shop", branch: "feat/cart", isWorktree: true)

private func node(_ pid: Int32, under parent: Int32, _ args: [String]) -> ProcessSample {
    ProcessSample(pid: pid, ppid: parent, execName: "node", args: args, cwd: "/w", footprint: 10, cpuPercent: 90, watts: 1)
}

private func causes(_ run: [ProcessSample]) -> [Cause] {
    let agent = ProcessSample(pid: 2, ppid: 1, execName: "claude", cwd: "/w")
    return Attribution.causes(processes: [agent, ProcessSample(pid: 3, ppid: 2, execName: "zsh")] + run, repo: { $0 == "/w" ? repo : nil })
}

private let system = SystemStats(timestamp: Date(), cores: 18, physicalMemory: 24, usedMemory: 12, appMemory: 1, wiredMemory: 1, compressedMemory: 1,
                                 cachedFiles: 1, freeMemoryPercent: 50, pressure: .normal, swapUsed: 0, swapTotal: 0, swapInPerSec: 0,
                                 swapOutPerSec: 0, cpuUser: 0, cpuSystem: 0, loadAverage: 1, diskReadPerSec: 0, diskWritePerSec: 0,
                                 diskWrittenSinceBoot: 0, uptime: 1, diskFree: 1, diskTotal: 2)

@Suite struct CheckTests {
    @Test func aTestRunIsItsOwnCauseWithItsWorkersAndNotABuild() throws {
        let all = causes([node(10, under: 3, ["node", "/w/node_modules/.bin/jest", "--silent"]),
                          node(11, under: 10, ["node", "/w/node_modules/jest-worker/build/workers/processChild.js"])])
        let run = try #require(all.first { $0.kind == .check })
        #expect(run.title == "Tests")
        #expect(run.pids == [10, 11])
        #expect(run.agentName == "claude")
        #expect(run.compilingPIDs.isEmpty) // Tests keep their speed.
        let snapshot = Snapshot(system: system, causes: all, findings: [], topProcesses: [])
        #expect(snapshot.builds.isEmpty)
        #expect(snapshot.checks.count == 1)
        #expect(snapshot.workloads.map(\.title) == ["shop · feat/cart"])
        #expect(snapshot.workloads[0].summary() == "Test run")
        // Freezing for memory leaves it alone; a person's own Pause does not.
        #expect(snapshot.pausable(snapshot.workloads[0], .tools).isEmpty)
        #expect(snapshot.pausable(snapshot.workloads[0], .everything) == [10, 11])
    }

    @Test func aRunForOneFileTakesNoSlot() {
        let all = causes([node(10, under: 3, ["node", "/w/node_modules/.bin/jest", "src/__tests__/cart.test.tsx"])])
        let snapshot = Snapshot(system: system, causes: all, findings: [], topProcesses: [])
        #expect(all.contains { $0.kind == .check })
        #expect(snapshot.checks.isEmpty)
    }

    @Test func aTypeCheckMayBeSlowedAndVitestIsKnownByItsNewName() throws {
        let types = try #require(causes([node(10, under: 3, ["node", "/w/node_modules/.bin/tsc", "--noEmit"])]).first { $0.kind == .check })
        #expect(types.title == "Type check")
        #expect(types.compilingPIDs == [10])
        #expect(causes([node(10, under: 3, ["node (vitest)"])]).contains { $0.kind == .check && $0.title == "Tests" })
        #expect(!causes([node(10, under: 3, ["node", "/w/node_modules/.bin/tsc", "--watch"])]).contains { $0.kind == .check })
    }

    @Test func offersToCloseTestBrowsersNothingHappensIn() throws {
        func browser(_ pid: Int32, quiet: TimeInterval, root: String) -> Cause {
            Cause(id: "browser:\(pid)", kind: .browser, title: "Test browser", detail: "", anchorPID: pid, pids: [pid],
                  repo: RepoInfo(root: root, project: root, branch: nil, isWorktree: true), agentName: nil, appPath: nil, footprint: 1_000,
                  cpuPercent: 0, diskWritePerSec: 0, quietFor: quiet)
        }
        let run = Cause(id: "check:9", kind: .check, title: "Tests", detail: "", anchorPID: 9, pids: [9],
                        repo: RepoInfo(root: "/busy", project: "/busy", branch: nil, isWorktree: true), agentName: nil, appPath: nil,
                        footprint: 1, cpuPercent: 90, diskWritePerSec: 0)
        let snapshot = Snapshot(system: system, causes: [browser(1, quiet: 1_200, root: "/a"), browser(2, quiet: 900, root: "/b"),
                                                         browser(3, quiet: 30, root: "/c"), browser(4, quiet: 1_200, root: "/busy"), run],
                                findings: [], topProcesses: [])
        let offer = try #require(snapshot.suggestions().first { $0.kind == .browsers })
        #expect(offer.subjects == ["browser:1", "browser:2"])
        #expect(offer.title == "2 unused test browsers")
        #expect(offer.line == "Nothing done in them for 15 min")
    }
}
