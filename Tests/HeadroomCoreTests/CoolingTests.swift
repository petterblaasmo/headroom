import Foundation
import Testing
@testable import HeadroomCore

/// Feeds a `Cooling` one sample every three seconds, the way the app does.
private struct Run {
    var cooling = Cooling()
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    /// `builds` are (pid, watts) pairs; each is an agent's build in a checkout of its own.
    mutating func pass(_ seconds: TimeInterval, _ celsius: Double?, builds: [(Int32, Double)], mode: HeatMode = .balanced,
                       handsOff: Set<String> = []) -> [Cooling.Step] {
        var steps: [Cooling.Step] = []
        for _ in 0..<Int(seconds / 3) {
            now.addTimeInterval(3)
            let causes = builds.map { build($0.0, watts: $0.1) }
            steps += cooling.step(Snapshot(system: system(celsius), causes: causes, findings: [], topProcesses: []), mode: mode,
                                  handsOff: handsOff, now: now)
        }
        return steps
    }
}

private func build(_ pid: Int32, watts: Double, agent: String? = "claude", repo: RepoInfo? = nil) -> Cause {
    Cause(id: "build:\(pid)", kind: .build, title: "Swift build", detail: "", anchorPID: pid, pids: [pid], repo: repo, agentName: agent,
          appPath: nil, footprint: 1, cpuPercent: 100, diskWritePerSec: 0, watts: watts, compilingPIDs: [pid])
}

private func system(_ celsius: Double?) -> SystemStats {
    SystemStats(timestamp: Date(), cores: 18, physicalMemory: 24, usedMemory: 12, appMemory: 1, wiredMemory: 1, compressedMemory: 1,
                cachedFiles: 1, freeMemoryPercent: 50, pressure: .normal, swapUsed: 0, swapTotal: 0, swapInPerSec: 0, swapOutPerSec: 0,
                cpuUser: 0.3, cpuSystem: 0.1, loadAverage: 4, diskReadPerSec: 0, diskWritePerSec: 0, diskWrittenSinceBoot: 0, uptime: 1,
                diskFree: 1, diskTotal: 2, temperature: celsius)
}

private func ids(_ steps: [Cooling.Step], slow: Bool) -> [String] {
    steps.compactMap { step in
        switch step {
        case .slow(let one): slow ? one.id : nil
        case .restore(let one, _): slow ? nil : one.id
        }
    }
}

private let two: [(Int32, Double)] = [(1, 6), (2, 11)]

@Suite struct CoolingTests {
    @Test func aCoolMacAndAShortPeakSlowNothing() {
        var run = Run()
        #expect(run.pass(300, 70, builds: two).isEmpty)
        #expect(run.pass(9, 100, builds: two).isEmpty)
        #expect(run.pass(120, 70, builds: two).isEmpty)
    }

    @Test func lastingHeatSlowsTheHungriestThenTheNext() {
        var run = Run()
        #expect(ids(run.pass(27, 95, builds: two), slow: true) == ["work:build:2"])
        #expect(run.pass(18, 95, builds: two).isEmpty)
        #expect(ids(run.pass(12, 95, builds: two), slow: true) == ["work:build:1"])
        #expect(run.cooling.isHot(now: run.now))
    }

    @Test func speedComesBackOneAtATimeOnceItHasCooled() {
        var run = Run()
        _ = run.pass(60, 95, builds: two)
        #expect(run.cooling.slowed.count == 2)
        // Between the two marks nothing changes: that is what keeps it from going back and forth.
        #expect(run.pass(90, 75, builds: two).isEmpty)
        #expect(ids(run.pass(75, 60, builds: two), slow: false) == ["work:build:1"])
        #expect(ids(run.pass(60, 60, builds: two), slow: false) == ["work:build:2"])
    }

    @Test func heatThatComesRightBackAsksForALongerCalm() {
        var run = Run()
        _ = run.pass(30, 95, builds: [(1, 6)])
        #expect(ids(run.pass(90, 60, builds: [(1, 6)]), slow: false) == ["work:build:1"])
        #expect(run.cooling.calmNeeded == 60)
        #expect(ids(run.pass(60, 95, builds: [(1, 6)]), slow: true) == ["work:build:1"])
        #expect(run.cooling.calmNeeded == 120)
    }

    @Test func balancedLetsABuildFinishAfterFiveMinutes() {
        var run = Run()
        _ = run.pass(30, 95, builds: [(1, 6)])
        let steps = run.pass(330, 95, builds: [(1, 6)])
        guard case .restore(_, let why) = steps.first else { return #expect(Bool(false), "expected it to be restored") }
        #expect(why == .tooLong)
        #expect(steps.count == 1)
    }

    @Test func theNextBuildInTheCheckoutIsSlowedAgain() {
        let repo = RepoInfo(root: "/w", project: "app", branch: "x", isWorktree: true)
        var cooling = Cooling()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func pass(_ seconds: Int, build pid: Int32) -> [Cooling.Step] {
            (0..<seconds / 3).flatMap { _ in
                now.addTimeInterval(3)
                let next = Snapshot(system: system(95), causes: [build(pid, watts: 9, repo: repo)], findings: [], topProcesses: [])
                return cooling.step(next, mode: .balanced, now: now)
            }
        }
        #expect(ids(pass(360, build: 1), slow: false).count == 1)
        #expect(pass(120, build: 1).isEmpty)
        let next = pass(30, build: 2)
        #expect(ids(next, slow: true).count == 1)
        #expect(cooling.slowed.first?.pids == [2])
    }

    @Test func coolSlowsAtOnceWhateverTheTemperatureAndFastNever() {
        var run = Run()
        #expect(Set(ids(run.pass(3, nil, builds: two, mode: .cool), slow: true)) == ["work:build:1", "work:build:2"])
        #expect(run.pass(900, 50, builds: two, mode: .cool).isEmpty)
        #expect(ids(run.pass(3, 50, builds: [(1, 6)], mode: .cool), slow: false) == ["work:build:2"])
        var fast = Run()
        #expect(fast.pass(300, 100, builds: two, mode: .fast).isEmpty)
    }

    @Test func leavesProjectsLeftAloneAndWhatAPersonLetThrough() {
        var run = Run()
        #expect(run.pass(60, 95, builds: [(1, 6)], handsOff: ["work:build:1"]).isEmpty)
        #expect(ids(run.pass(3, 95, builds: [(1, 6)]), slow: true) == ["work:build:1"])
        run.cooling.letGo("work:build:1", now: run.now)
        #expect(run.pass(300, 95, builds: [(1, 6)]).isEmpty)
    }

    @Test func aPersonsOwnBuildKeepsItsSpeed() {
        func compiling(agent: String?, worktree: Bool) -> [Int32] {
            let repo = RepoInfo(root: "/w", project: "app", branch: "x", isWorktree: worktree)
            let snapshot = Snapshot(system: system(95), causes: [build(1, watts: 9, agent: agent, repo: repo)], findings: [], topProcesses: [])
            return snapshot.slowable(snapshot.workloads[0]).flatMap(\.pids)
        }
        #expect(compiling(agent: nil, worktree: false).isEmpty)
        #expect(compiling(agent: "claude", worktree: false) == [1])
        // Started through a build queue, which leaves nothing to say an agent asked for it.
        #expect(compiling(agent: nil, worktree: true) == [1])
    }

    @Test func onlyCompilersOfATestRunAreSlowed() throws {
        func pids(_ driver: String, _ args: [String]) throws -> [Int32] {
            let processes = [ProcessSample(pid: 10, ppid: 1, execName: driver, args: [driver] + args),
                             ProcessSample(pid: 11, ppid: 10, execName: "swift-frontend"), ProcessSample(pid: 12, ppid: 10, execName: "xctest")]
            return try #require(Attribution.causes(processes: processes, repo: { _ in nil }).first { $0.kind == .build }).compilingPIDs
        }
        #expect(try pids("swift-build", []) == [10, 11, 12])
        #expect(try pids("swift-test", []) == [11])
        #expect(try pids("xcodebuild", ["-scheme", "App", "build"]) == [10, 11, 12])
        #expect(try pids("xcodebuild", ["test", "-scheme", "App"]) == [11])
        #expect(try pids("cargo", ["test"]) == [11])
    }

    private static let checkout = RepoInfo(root: "/w", project: "shop", branch: "x", isWorktree: true)

    private static func cause(_ id: String, _ kind: CauseKind, _ pids: [Int32], watts: Double, agent: String? = "claude",
                              repo: RepoInfo? = checkout) -> Cause {
        Cause(id: id, kind: kind, title: id, detail: "", anchorPID: pids[0], pids: pids, repo: repo, agentName: agent, appPath: nil,
              footprint: 1, cpuPercent: 90, diskWritePerSec: 0, watts: watts)
    }

    /// Steps `cooling` through `seconds` at `celsius` with the same things running.
    private static func pass(_ cooling: inout Cooling, _ now: inout Date, _ seconds: Int, _ celsius: Double, _ causes: [Cause],
                             mode: HeatMode = .balanced) -> [Cooling.Step] {
        (0..<seconds / 3).flatMap { _ in
            now.addTimeInterval(3)
            return cooling.step(Snapshot(system: system(celsius), causes: causes, findings: [], topProcesses: []), mode: mode, now: now)
        }
    }

    @Test func testsAndBrowsersAreSlowedOnlyWhenABuildWasNotEnough() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let other = RepoInfo(root: "/v", project: "mail", branch: "y", isWorktree: true)
        let running = [build(1, watts: 9, repo: Self.checkout), Self.cause("check:5", .check, [5, 6], watts: 3, repo: other),
                       Self.cause("browser:7", .browser, [7], watts: 1, repo: other)]
        _ = Self.pass(&cooling, &now, 30, 95, running)
        #expect(cooling.slowed.map(\.key) == ["work:/w/compilers"])
        _ = Self.pass(&cooling, &now, 27, 95, running)
        #expect(cooling.slowed.map(\.key) == ["work:/w/compilers", "work:/v/rest"])
        #expect(cooling.slowed.last?.pids == [5, 6, 7])
        // They get their speed back first.
        let back = Self.pass(&cooling, &now, 78, 60, running)
        #expect(ids(back, slow: false) == ["work:/v"])
        #expect(cooling.slowed.map(\.key) == ["work:/w/compilers"])
    }

    @Test func aTestThatStartsWhileOthersAreSlowedDoesNotWaitItsTurn() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = Self.cause("check:5", .check, [5], watts: 3)
        _ = Self.pass(&cooling, &now, 30, 95, [first])
        #expect(cooling.slowed.count == 1)
        let second = Self.cause("browser:7", .browser, [7], watts: 1, repo: RepoInfo(root: "/v", project: "mail", branch: "y", isWorktree: true))
        #expect(ids(Self.pass(&cooling, &now, 3, 95, [first, second]), slow: true) == ["work:/v"])
    }

    @Test func coolLeavesTestsAtFullSpeedUntilItIsHotAndNeverForMoreThanFiveMinutes() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let running = [build(1, watts: 9, repo: Self.checkout), Self.cause("check:5", .check, [5], watts: 3)]
        _ = Self.pass(&cooling, &now, 120, 60, running, mode: .cool)
        #expect(cooling.slowed.map(\.part) == [.compilers])
        _ = Self.pass(&cooling, &now, 60, 95, running, mode: .cool)
        #expect(cooling.slowed.map(\.part) == [.compilers, .rest])
        _ = Self.pass(&cooling, &now, 330, 95, running, mode: .cool)
        #expect(cooling.slowed.map(\.part) == [.compilers])
    }

    @Test func anAgentsNextCommandIsSlowedAfterOneThatHadItsFiveMinutes() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        func agent(_ tasks: [Int32: [Int32]]) -> Cause {
            var cause = Self.cause("agent:2", .agent, [2] + tasks.values.flatMap { $0 }, watts: 6)
            cause.tasks = tasks
            return cause
        }
        _ = Self.pass(&cooling, &now, 30, 95, [agent([10: [11]])])
        #expect(cooling.slowed.first?.pids == [11]) // Not the agent itself.
        _ = Self.pass(&cooling, &now, 360, 95, [agent([10: [11]])])
        #expect(cooling.slowed.isEmpty)
        _ = Self.pass(&cooling, &now, 30, 95, [agent([10: [11, 12], 20: [21]])])
        #expect(cooling.slowed.first?.pids == [21])
    }

    @Test func serversAndTheAppInFrontKeepTheirSpeed() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let copy = Self.cause("app:/w/build/Shop.app", .testApp, [30], watts: 5, agent: nil)
        let server = Self.cause("server:/w", .server, [40], watts: 5)
        #expect(Self.pass(&cooling, &now, 60, 95, [server]).isEmpty)
        cooling.inFront = 30
        #expect(Self.pass(&cooling, &now, 60, 95, [server, copy]).isEmpty)
        cooling.inFront = nil
        _ = Self.pass(&cooling, &now, 30, 95, [server, copy])
        #expect(cooling.slowed.first?.pids == [30])
    }

    @Test func aCommandSomethingMayConnectToIsAServerWhateverItsName() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        var agent = Self.cause("agent:2", .agent, [2, 11, 12, 21], watts: 6)
        agent.tasks = [10: [11, 12], 20: [21]]
        let snapshot = Snapshot(system: system(95), causes: [agent], findings: [], topProcesses: [])
        #expect(cooling.mayServe(in: snapshot) == [11, 12, 21])
        cooling.serving = [12] // `python3 -m http.server`, say.
        _ = Self.pass(&cooling, &now, 30, 95, [agent])
        #expect(cooling.slowed.first?.pids == [21])
        #expect(!cooling.hasMore(in: snapshot))
    }

    @Test func aBrowserWindowInFrontKeepsItsSpeedToo() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        cooling.inFront = 7
        #expect(Self.pass(&cooling, &now, 60, 95, [Self.cause("browser:7", .browser, [7, 8], watts: 5)]).isEmpty)
    }

    @Test func aPersonsOwnTestsBesideAnAgentKeepTheirSpeed() {
        let main = RepoInfo(root: "/m", project: "shop", branch: "main", isWorktree: false)
        let causes = [Self.cause("agent:2", .agent, [2], watts: 1, repo: main), Self.cause("check:5", .check, [5], watts: 5, agent: nil, repo: main)]
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Self.pass(&cooling, &now, 60, 95, causes).isEmpty)
    }

    @Test func aBuildThatHadItsFiveMinutesIsNotForgottenBetweenTwoCompilers() {
        var cooling = Cooling(), now = Date(timeIntervalSince1970: 1_800_000_000)
        var tests = Self.cause("build:1", .build, [1], watts: 9)
        tests.compilingPIDs = [1]
        _ = Self.pass(&cooling, &now, 345, 95, [tests])
        #expect(cooling.slowed.isEmpty)
        var between = tests
        between.compilingPIDs = []
        cooling.inFront = 1 // Only the compilers matter here.
        _ = Self.pass(&cooling, &now, 3, 95, [between])
        cooling.inFront = nil
        _ = Self.pass(&cooling, &now, 60, 95, [tests])
        #expect(cooling.slowed.isEmpty)
    }

    @Test func webKitsHelpersGoWithTheBrowserThatStartedThem() throws {
        let folder = "/Users/me/Library/Caches/ms-playwright/webkit-2388"
        func helper(_ pid: Int32, age: TimeInterval) -> ProcessSample {
            // launchd starts it, and the app the agent lives in answers for it.
            ProcessSample(pid: pid, ppid: 1, execName: "com.apple.WebKit", path: "\(folder)/com.apple.WebKit.GPU.xpc/Contents/MacOS/GPU", responsiblePID: 90, age: age)
        }
        func run(_ agent: Int32, _ browser: Int32, age: TimeInterval) -> [ProcessSample] {
            [ProcessSample(pid: agent, ppid: 90, execName: "claude", cwd: "/w"), ProcessSample(pid: agent + 1, ppid: agent, execName: "zsh"),
             ProcessSample(pid: browser, ppid: agent + 1, execName: "Playwright", path: "\(folder)/Playwright.app/Contents/MacOS/Playwright", age: age)]
        }
        let app = ProcessSample(pid: 90, ppid: 1, execName: "T3 Code", path: "/Applications/T3 Code.app/Contents/MacOS/T3 Code")
        let causes = Attribution.causes(processes: [app] + run(10, 15, age: 100) + run(20, 25, age: 40) + [helper(30, age: 99), helper(31, age: 39)],
                                        repo: { _ in nil })
        #expect(causes.first { $0.id == "browser:15" }?.pids == [15, 30])
        #expect(causes.first { $0.id == "browser:25" }?.pids == [25, 31])
        #expect(causes.first { $0.id == "browser:25" }?.agentPID == 20)
    }

    @Test func knowsTheCopiesOfAnAppAnAgentOpened() throws {
        func kind(_ path: String) throws -> Cause {
            let app = ProcessSample(pid: 10, ppid: 1, execName: "Shop", path: path)
            // WebKit's helpers belong to whoever answers for them.
            let page = ProcessSample(pid: 11, ppid: 1, execName: "com.apple.WebKit", path: "/System/Library/x/com.apple.WebKit.WebContent", responsiblePID: 10)
            return try #require(Attribution.causes(processes: [app, page], repo: {
                $0.hasPrefix("/w") ? Self.checkout : $0.hasPrefix("/main") ? RepoInfo(root: "/main", project: "shop", branch: "main", isWorktree: false) : nil
            }).first)
        }
        let copy = try kind("/w/build/Shop.app/Contents/MacOS/Shop")
        #expect(copy.kind == .testApp)
        #expect(copy.pids == [10, 11])
        #expect(copy.title == "Shop test copy")
        #expect(copy.repo?.root == "/w")
        #expect(try kind("/private/tmp/claude-501/x/Shop.app/Contents/MacOS/Shop").kind == .testApp)
        #expect(try kind("/private/var/folders/a/b/T/try/Shop.app/Contents/MacOS/Shop").kind == .testApp)
        // A person's own: installed, built in their main checkout, or just downloaded.
        for path in ["/Applications", "/main/build", "/private/var/folders/a/b/T/AppTranslocation/1/d"] {
            #expect(try kind("\(path)/Shop.app/Contents/MacOS/Shop").kind == .app)
        }
    }

    @Test func knowsAPlaywrightBrowserAProjectKeepsToItself() {
        let path = "/w/node_modules/playwright-core/.local-browsers/webkit-2413/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU.Development"
        #expect(Attribution.causes(processes: [ProcessSample(pid: 9, ppid: 1, execName: "com.apple.WebKit", path: path)], repo: { _ in nil }).first?.kind == .browser)
    }
}
