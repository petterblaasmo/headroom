import Foundation
import Testing
@testable import HeadroomCore

@Test(arguments: [
    "swift build", "swift build -c release --product Search", "cd ~/w/t3-1 && swift test --filter X",
    "./build.sh", "bash scripts/build.sh release", "xcodebuild -scheme Acme build", "pnpm build", "npm run build",
    "CI=1 swift build", "time swift build -j 8", "cargo test", "npx next build",
])
func recognisesHeavyBuilds(_ command: String) {
    #expect(BuildGate.isHeavyBuild(command))
}

@Test(arguments: [
    "git commit -m \"fix swift build\"", "echo swift build", "swift --version", "xcodebuild -list", "ls build",
    "grep -r 'swift build' .", "pnpm dev", "swift package resolve", "rg build.sh",
    "git commit -F - <<'EOF'\nfix: speed up swift build\n\nswift build is slow\nEOF",
])
func ignoresEverythingElse(_ command: String) {
    #expect(!BuildGate.isHeavyBuild(command))
}

private func build(_ pid: Int32) -> Cause {
    Cause(id: "build:\(pid)", kind: .build, title: "Swift build", detail: "", anchorPID: pid, pids: [pid],
          repo: RepoInfo(root: "/w", project: "app", branch: "b\(pid)", isWorktree: true), agentName: "claude",
          appPath: nil, footprint: 0, cpuPercent: 0, diskWritePerSec: 0)
}

@Test func admitsWhenASlotIsFree() {
    let ticket = BuildGate.Ticket(pid: 1, cwd: "/w", command: "swift build")
    let verdict = BuildGate.decide(ticket: ticket, state: .init(), runningBuilds: [build(10)], pressure: .warning,
                                   settings: HeadroomSettings())
    #expect(verdict == .admit)
}

@Test func waitsWhenSlotsAreFullOrMemoryIsCritical() {
    let ticket = BuildGate.Ticket(pid: 1, cwd: "/w", command: "swift build")
    let full = BuildGate.decide(ticket: ticket, state: .init(), runningBuilds: [build(10), build(11)], pressure: .normal,
                                settings: HeadroomSettings())
    #expect(full == .wait("2 of 2 build slots are in use (Swift build b10, Swift build b11)"))
    let critical = BuildGate.decide(ticket: ticket, state: .init(), runningBuilds: [], pressure: .critical, settings: HeadroomSettings())
    #expect(critical == .wait("memory pressure is critical"))
}

@Test func freshReservationsHoldSlotsUntilTheBuildShowsUp() {
    let ticket = BuildGate.Ticket(pid: 1, cwd: "/w", command: "swift build")
    let starting = BuildGate.Ticket(pid: 2, since: Date().addingTimeInterval(-10), cwd: "/v", command: "swift build")
    let stale = BuildGate.Ticket(pid: 3, since: Date().addingTimeInterval(-120), cwd: "/u", command: "swift build")
    let state = BuildGate.State(reservations: [starting, stale])
    let verdict = BuildGate.decide(ticket: ticket, state: state, runningBuilds: [build(10)], pressure: .normal, settings: HeadroomSettings())
    #expect(verdict != .admit)
}

@Test func waitersGoFirstComeFirstServed() {
    let first = BuildGate.Ticket(pid: 1, since: Date().addingTimeInterval(-60), cwd: "/a", command: "swift build")
    let second = BuildGate.Ticket(pid: 2, since: Date().addingTimeInterval(-30), cwd: "/b", command: "swift build")
    let state = BuildGate.State(waiting: [first, second])
    // One slot free: only the oldest waiter may take it.
    let settings = HeadroomSettings()
    #expect(BuildGate.decide(ticket: second, state: state, runningBuilds: [build(10)], pressure: .normal, settings: settings)
        == .wait("1 other build is queued first"))
    #expect(BuildGate.decide(ticket: first, state: state, runningBuilds: [build(10)], pressure: .normal, settings: settings) == .admit)
}

@Test func orderedJSONRoundTripsClaudeCodeFormatting() throws {
    let text = """
    {
      "hooks": {
        "SessionStart": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "echo \\"hi\\" | tr a b\\n",
                "timeout": 10
              }
            ]
          }
        ]
      },
      "enabledPlugins": {},
      "theme": "dark",
      "flags": [],
      "n": -1.5e3,
      "ok": true,
      "nothing": null,
      "emoji": "æøå 🚀"
    }
    """
    #expect(try OrderedJSON.parse(text).serialized() == text)
}

@Test func hookInstallIsIdempotentAndReversible() throws {
    let original = try OrderedJSON.parse("""
    {"theme": "dark", "hooks": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "orca"}]}], "Stop": []}}
    """)
    let once = HookInstaller.installing(into: original, cli: "/u/.local/bin/headroom", timeout: 540)
    let twice = HookInstaller.installing(into: once, cli: "/u/.local/bin/headroom", timeout: 540)
    #expect(once == twice)
    #expect(HookInstaller.isInstalled(in: once))
    let groups = once["hooks"]?["PreToolUse"]?.arrayValue ?? []
    #expect(groups.count == 2)
    #expect(groups.last?["matcher"] == .string("Bash"))
    #expect(groups.last?["hooks"]?.arrayValue?.first?["timeout"] == .number("540"))
    #expect(HookInstaller.removing(from: once) == original)
}

@Test func aBuildAPersonLetThroughStartsWhateverElseIsRunning() throws {
    let waiting = BuildGate.Ticket(id: "a", pid: 1, cwd: "/w", command: "swift build")
    var state = BuildGate.State(waiting: [waiting])
    var settings = HeadroomSettings()
    settings.maxConcurrentBuilds = 0
    #expect(BuildGate.decide(ticket: waiting, state: state, runningBuilds: [], pressure: .critical, settings: settings) != .admit)
    state.passes = ["a"]
    #expect(BuildGate.decide(ticket: waiting, state: state, runningBuilds: [], pressure: .critical, settings: settings) == .admit)
    // A state file from before there were passes still reads.
    let old = Data(#"{"reservations":[],"waiting":[]}"#.utf8)
    #expect(try JSONDecoder.gate.decode(BuildGate.State.self, from: old) == BuildGate.State())
}

@Test func aPersonsThreadGoesBeforeAgentsThreadsThenOldestFirst() {
    let now = Date()
    func ticket(_ id: String, _ age: TimeInterval, person: Bool?) -> BuildGate.Ticket {
        BuildGate.Ticket(id: id, pid: 1, since: now.addingTimeInterval(-age), cwd: "/w", command: "swift build", fromPerson: person)
    }
    var state = BuildGate.State()
    state.enqueue(ticket("agent-old", 300, person: false))
    state.enqueue(ticket("unknown", 200, person: nil))
    state.enqueue(ticket("person-new", 10, person: true))
    state.enqueue(ticket("person-old", 100, person: true))
    state.enqueue(ticket("agent-new", 5, person: false))
    #expect(state.waiting.map(\.id) == ["person-old", "person-new", "agent-old", "unknown", "agent-new"])
    var settings = HeadroomSettings()
    settings.maxConcurrentBuilds = 1
    #expect(BuildGate.decide(ticket: state.waiting[0], state: state, runningBuilds: [], pressure: .normal, settings: settings) == .admit)
    #expect(BuildGate.decide(ticket: state.waiting[2], state: state, runningBuilds: [], pressure: .normal, settings: settings) != .admit)
}

@Test func whoStartedAThreadComesFromT3Code() {
    func show(_ fields: String) -> AgentThreads.Run { { _ in #"{"thread":{\#(fields)}}"# } }
    #expect(AgentThreads.startedByPerson("t", run: show(#""createdBy":"user","parentThreadId":null"#)) == true)
    #expect(AgentThreads.startedByPerson("t", run: show(#""createdBy":"agent","parentThreadId":null"#)) == false)
    #expect(AgentThreads.startedByPerson("t", run: show(#""createdBy":"user","parentThreadId":"p""#)) == false)
    #expect(AgentThreads.startedByPerson("t", run: { _ in nil }) == nil)
}

@Test func theBuildIsPickedOutOfWhatTheAgentWrappedAroundIt() {
    #expect(BuildGate.heavyPart(of: "cd ~/app && swift test 2>&1 | tail -5") == "swift test")
    #expect(BuildGate.heavyPart(of: "git status") == nil)
    #expect(BuildGate.Ticket(pid: 1, cwd: "/Users/me/Sites/shop", command: "x").name == "shop")
    #expect(BuildGate.Ticket(pid: 1, cwd: "/w", command: "x", title: "shop · main").name == "shop · main")
}

@Test func aProjectCanBeLeftAlone() throws {
    var settings = HeadroomSettings()
    #expect(!settings.leavesAlone("shop"))
    #expect(settings.longestPause == 300)
    settings.leaveAlone("shop", true)
    settings.leaveAlone("blog", true)
    settings.leaveAlone("shop", true)
    #expect(settings.exempt == ["blog", "shop"])
    #expect(settings.leavesAlone("shop"))
    settings.leaveAlone("shop", false)
    settings.leaveAlone("blog", false)
    #expect(settings.exempt == nil)
    #expect(HeadroomSettings.project(in: "shop · feat/cart") == "shop")
    #expect(HeadroomSettings.project(in: "shop") == "shop")
    // A settings file from before these rules still reads.
    let old = Data(#"{"gateEnabled":true,"maxConcurrentBuilds":3,"maxWaitSeconds":480}"#.utf8)
    #expect(try JSONDecoder().decode(HeadroomSettings.self, from: old).maxConcurrentBuilds == 3)
}

@Test func aBuildPastTheLongestWaitRunsWhenMemoryKeepsUp() {
    #expect(BuildGate.runsAfterLongestWait(stats(pressure: .normal)))
    #expect(!BuildGate.runsAfterLongestWait(stats(pressure: .warning)))
    #expect(!BuildGate.runsAfterLongestWait(stats(pressure: .normal, swapRate: 40 * 1_048_576)))
}

@Test(arguments: [
    "npx jest", "npm test", "npm run check", "pnpm typecheck", "npx tsc --noEmit", "cd app && npx vitest run --reporter dot 2>&1 | tail",
    "npm run test:unit -- --silent", "pnpm exec playwright test", "node_modules/.bin/tsc -p .", "bun test", "npx --yes tsc --noEmit",
    "npx jest --config jest.config.ts", "CI=1 yarn jest",
])
func wholeProjectChecksStandInTheirOwnLine(_ command: String) {
    #expect(BuildGate.heavy(command)?.lane == .check)
    #expect(!BuildGate.isHeavyBuild(command))
}

@Test(arguments: [
    "npx jest src/features/meals/__tests__/meal.test.tsx", "npx vitest run src/lib/date.spec.ts", "npx tsc --version", "npx vitest --watch",
    "npx playwright install", "npx playwright test e2e/login.spec.ts:12", "npm run dev", "npm install", "git commit -m 'npm test'",
    "npx eslint .", "node server.js", "npm run testimonials", "ls node_modules/.bin/jest", "npm test -- src/a.test.ts",
])
func aSingleFileAndEverythingElseGoesStraightThrough(_ command: String) {
    #expect(BuildGate.heavy(command) == nil)
}

@Test func aCommandThatChecksAndBuildsGoesWithTheBuilds() {
    #expect(BuildGate.heavy("npm test && npm run build")?.lane == .build)
    #expect(BuildGate.heavy("npm test 2>&1 | tail -5")?.part == "npm test")
}

@Test func buildsAndChecksDoNotWaitForEachOther() throws {
    let check = BuildGate.Ticket(id: "c", pid: 1, cwd: "/w", command: "npx jest", lane: .check)
    let state = BuildGate.State(reservations: [BuildGate.Ticket(pid: 2, cwd: "/w", command: "swift build"),
                                               BuildGate.Ticket(pid: 3, cwd: "/w", command: "swift build", lane: .build)],
                                waiting: [BuildGate.Ticket(pid: 4, cwd: "/w", command: "swift build")])
    let settings = HeadroomSettings()
    #expect(BuildGate.decide(ticket: check, state: state, runningBuilds: [], pressure: .normal, settings: settings) == .admit)
    #expect(BuildGate.decide(ticket: check, state: state, runningBuilds: [build(10), build(11)], pressure: .normal, settings: settings)
        == .wait("2 of 2 test slots are in use (Swift build b10, Swift build b11)"))
    #expect(settings.longestWait(.check) == 120)
    #expect(settings.longestWait(.build) == 480)
}
