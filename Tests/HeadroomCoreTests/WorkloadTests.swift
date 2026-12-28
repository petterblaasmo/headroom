import Foundation
import Testing
@testable import HeadroomCore

private let gb: UInt64 = 1_073_741_824
private let site = "/Users/me/Sites/shop"
private let other = "/Users/me/Sites/blog"
private let playwright = "/Users/me/Library/Caches/ms-playwright"

private func resolve(_ path: String) -> RepoInfo? {
    if path.hasPrefix(site) { return RepoInfo(root: site, project: "shop", branch: "feat/cart", isWorktree: false) }
    if path.hasPrefix(other) { return RepoInfo(root: other, project: "blog", branch: "main", isWorktree: false) }
    return nil
}

/// An agent testing a web shop: it runs a test runner through a shell, the runner drives two headless browsers,
/// and a dev server it started earlier is still up. A second dev server was left behind in another checkout.
private func webTree() -> [ProcessSample] {
    let host = "/Applications/T3 Code.app/Contents/MacOS/T3 Code"
    return [
        ProcessSample(pid: 100, ppid: 1, execName: "T3 Code", path: host, footprint: gb),
        ProcessSample(pid: 200, ppid: 100, execName: "claude", path: "/Users/me/.local/bin/claude", responsiblePID: 100, cwd: site, footprint: gb / 8),
        // The agent's own helpers: its watchdog and an MCP server.
        ProcessSample(pid: 201, ppid: 200, execName: "sh", path: "/bin/sh", responsiblePID: 100),
        ProcessSample(pid: 202, ppid: 200, execName: "node", path: "/opt/homebrew/bin/node", responsiblePID: 100, args: ["node", "/x/mcp-server.js"], cwd: site, footprint: gb / 16),
        // A tool call: the shell, then the test runner.
        ProcessSample(pid: 210, ppid: 200, execName: "zsh", path: "/bin/zsh", responsiblePID: 100),
        ProcessSample(pid: 211, ppid: 210, execName: "node", path: "/opt/homebrew/bin/node", responsiblePID: 100, args: ["node", "\(site)/node_modules/.bin/playwright", "test"], cwd: site, footprint: gb / 2, cpuPercent: 80),
        // Chromium's helpers are its children.
        ProcessSample(pid: 220, ppid: 211, execName: "chrome-headless-", path: "\(playwright)/chromium_headless_shell-1200/chrome-headless-shell", responsiblePID: 100, footprint: gb / 8),
        ProcessSample(pid: 221, ppid: 220, execName: "chrome-headless-", path: "\(playwright)/chromium_headless_shell-1200/chrome-headless-shell", responsiblePID: 100, footprint: gb / 4),
        // WebKit's are started by launchd and only answer to it.
        ProcessSample(pid: 230, ppid: 211, execName: "Playwright", path: "\(playwright)/webkit-2388/Playwright.app/Contents/MacOS/Playwright", responsiblePID: 230, footprint: gb / 16),
        ProcessSample(pid: 231, ppid: 1, execName: "com.apple.WebKit.WebContent", path: "\(playwright)/webkit-2388/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent.Development", responsiblePID: 230, footprint: gb / 4),
        // The dev server, started through another shell.
        ProcessSample(pid: 240, ppid: 200, execName: "zsh", path: "/bin/zsh", responsiblePID: 100),
        ProcessSample(pid: 241, ppid: 240, execName: "node", path: "/opt/homebrew/bin/node", responsiblePID: 100, args: ["npm", "run", "dev"], cwd: site, footprint: gb / 16),
        ProcessSample(pid: 242, ppid: 241, execName: "node", path: "/opt/homebrew/bin/node", responsiblePID: 100, args: ["node", "\(site)/node_modules/.bin/next", "dev"], cwd: site, footprint: gb / 8),
        ProcessSample(pid: 243, ppid: 242, execName: "node", path: "/opt/homebrew/bin/node", responsiblePID: 100, args: ["next-server (v16.1.0)"], cwd: site, footprint: gb / 2),
        // Left behind by an agent that is gone: its parent died, so it hangs under launchd.
        ProcessSample(pid: 300, ppid: 1, execName: "node", path: "/opt/homebrew/bin/node", responsiblePID: 100, args: ["next-server (v16.1.0)"], cwd: other, footprint: gb / 2),
        ProcessSample(pid: 301, ppid: 300, execName: "node", path: "/opt/homebrew/bin/node", responsiblePID: 100, args: ["node", "\(other)/.next/dev/build/chunks/worker.js"], cwd: other, footprint: gb / 4),
    ]
}

private func causes(_ processes: [ProcessSample] = webTree()) -> [Cause] {
    Attribution.causes(processes: processes, repo: resolve)
}

private func snapshot(_ causes: [Cause]) -> Snapshot {
    Snapshot(system: stats(), causes: causes, findings: [], topProcesses: [])
}

@Test func testBrowsersAreToldApartFromTheAgent() throws {
    let all = causes()
    let chromium = try #require(all.first { $0.id == "browser:220" })
    #expect(chromium.kind == .browser)
    #expect(chromium.title == "Test browser")
    #expect(chromium.pids == [220, 221])
    #expect(chromium.agentPID == 200)
    // The helper launchd started goes with the browser that answers for it.
    let webkit = try #require(all.first { $0.id == "browser:230" })
    #expect(webkit.pids == [230, 231])
    #expect(webkit.agentPID == 200)
}

@Test func aDevServerIsOneCausePerCheckout() throws {
    let all = causes()
    let server = try #require(all.first { $0.id == "server:\(site)" })
    #expect(server.kind == .server)
    #expect(server.title == "Dev server")
    #expect(server.pids == [241, 242, 243])
    #expect(server.detail == "shop · feat/cart · claude agent")
    // An orphan is its checkout's, not the app's that once started it.
    let orphan = try #require(all.first { $0.id == "server:\(other)" })
    #expect(orphan.pids == [300, 301])
    #expect(orphan.agentPID == nil)
    let host = try #require(all.first { $0.kind == .app })
    #expect(host.pids == [100])
}

@Test func onlyWhatAnAgentRunsThroughAShellIsATask() throws {
    // A script this time: a test runner is a cause of its own.
    var tree = webTree()
    let script = try #require(tree.firstIndex { $0.pid == 211 })
    tree[script].args = ["node", "scripts/seed.js"]
    let agent = try #require(causes(tree).first { $0.id == "agent:200" })
    #expect(agent.pids == [200, 201, 202, 210, 211, 240])
    // Not the agent, its watchdog or its MCP server, and not the shells, which only wait.
    #expect(agent.taskPIDs == [211])
}

@Test func devServerNamesAreRecognised() {
    func node(_ args: String...) -> ProcessSample { ProcessSample(pid: 1, ppid: 1, execName: "node", args: args) }
    #expect(Known.isDevServer(node("node", "/w/node_modules/.bin/next", "dev", "--turbopack")))
    #expect(Known.isDevServer(node("node", "/w/node_modules/.bin/vite")))
    #expect(Known.isDevServer(node("npm", "run", "dev")))
    #expect(Known.isDevServer(node("npm run dev")))
    #expect(Known.isDevServer(node("node", "/opt/homebrew/bin/pnpm", "dev")))
    #expect(Known.isDevServer(node("next-server (v16.1.0)")))
    #expect(!Known.isDevServer(node("node", "/w/node_modules/.bin/next", "build")))
    #expect(!Known.isDevServer(node("node", "/w/node_modules/.bin/vite", "build")))
    #expect(!Known.isDevServer(node("npm", "run", "build")))
    #expect(!Known.isDevServer(node("node", "server.js")))
}

@Test func aWorkloadGathersEverythingOneAgentRuns() throws {
    let snapshot = snapshot(causes())
    let work = try #require(snapshot.workload("work:\(site)"))
    #expect(work.title == "shop · feat/cart")
    #expect(work.project == "shop")
    #expect(work.agentIDs == ["agent:200"])
    #expect(Set(work.browserIDs) == ["browser:220", "browser:230"])
    #expect(work.checkIDs == ["check:211"])
    #expect(work.serverIDs == ["server:\(site)"])
    #expect(work.footprint == webTree().filter { $0.pid >= 200 && $0.pid < 300 }.reduce(0) { $0 + $1.footprint })
    #expect(work.summary() == "2 test browsers, test run, dev server")
    #expect(work.summary(pausedFor: 40) == "Paused 40 s ago · 2 test browsers, test run, dev server")
    #expect(work.summary(pausedFor: 3) == "Paused just now · 2 test browsers, test run, dev server")
    #expect(work.toolsLine == "2 test browsers")
    // The host app is no workload, and the orphan is one of its own.
    #expect(snapshot.workloads.map(\.id).sorted() == ["work:\(other)", "work:\(site)"])
    #expect(snapshot.workload("work:\(other)")?.summary() == "Dev server")
}

@Test func aPauseNeverTouchesTheAgentItself() throws {
    let snapshot = snapshot(causes())
    let work = try #require(snapshot.workload("work:\(site)"))
    // By itself Headroom freezes the browsers; the test run and the dev server only when a person asks.
    #expect(snapshot.pausable(work, .tools) == [220, 221, 230, 231])
    #expect(snapshot.pausable(work, .everything) == [211, 220, 221, 230, 231, 241, 242, 243])
    #expect(snapshot.toolBytes(work) == gb / 8 + gb / 4 + gb / 16 + gb / 4)
}

@Test func buildsBelongToTheAgentsCheckoutWhereverTheyRun() throws {
    // The agent sits in one checkout and builds a package in a folder outside any repository.
    let processes = [
        ProcessSample(pid: 200, ppid: 1, execName: "claude", cwd: site, footprint: gb / 8),
        ProcessSample(pid: 210, ppid: 200, execName: "zsh"),
        ProcessSample(pid: 211, ppid: 210, execName: "swift-build", args: ["swift-build"], cwd: "/tmp/scratch", footprint: 2 * gb),
    ]
    let snapshot = snapshot(causes(processes))
    #expect(snapshot.workloads.count == 1)
    #expect(snapshot.workloads[0].title == "shop · feat/cart")
    #expect(snapshot.workloads[0].buildIDs == ["build:211"])
    #expect(snapshot.workloads[0].summary() == "Build")
    var resting = snapshot.workloads[0]
    resting.buildIDs = []
    #expect(resting.summary() == "Working")
}

@Test func leftoversNeedAnHourOfQuietAndNoBuildBesideThem() {
    var work = Workload(id: "work:/w", title: "shop", footprint: gb, cpuPercent: 0, browserIDs: ["browser:1"], serverIDs: ["server:/w"])
    #expect(work.leftoverIDs.isEmpty)
    work.quietFor = 20 * 60
    #expect(work.leftoverIDs.isEmpty)
    #expect(work.summary() == "Idle for 20 min · test browser, dev server")
    work.quietFor = 3_600
    #expect(work.leftoverIDs == ["server:/w", "browser:1"])
    #expect(work.isLeftover)
    // With its agent still there, the servers can go but the workload is not just leftovers.
    work.agentIDs = ["agent:9"]
    #expect(work.leftoverIDs == ["server:/w", "browser:1"])
    #expect(!work.isLeftover)
    work.buildIDs = ["build:2"]
    #expect(work.leftoverIDs.isEmpty)
}

@Test func aServerWhosePortsAreKnownIsALeftoverAfterTenMinutesWithNobodyConnected() {
    var work = Workload(id: "work:/w", title: "shop", footprint: gb, cpuPercent: 0, serverIDs: ["server:/w"], ports: [3000])
    work.quietFor = 9 * 60
    #expect(work.leftoverIDs.isEmpty)
    work.quietFor = 10 * 60
    #expect(work.leftoverIDs == ["server:/w"])
    #expect(work.summary() == "Idle for 10 min · port 3000")
    #expect(work.summary(pausedFor: 40) == "Paused 40 s ago · dev server")
    // Without a port to look at, only the CPU says whether it is used, and that takes an hour to trust.
    work.ports = []
    #expect(work.leftoverIDs.isEmpty)
    work.serverIDs = ["server:/w", "server:/x"]
    work.ports = [3000, 3001]
    #expect(work.summary() == "Idle for 10 min · 2 dev servers")
}

@Test func aPageOpenOnAServerKeepsItFromGoingQuiet() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var lastBusy: [String: Date] = [:]
    var server = Workload(id: "work:/w", title: "shop", footprint: gb, cpuPercent: 0.1, serverIDs: ["server:/w"], ports: [3000], clients: 1)
    _ = Workloads.timed([server], lastBusy: &lastBusy, now: start)
    var timed = Workloads.timed([server], lastBusy: &lastBusy, now: start.addingTimeInterval(7_200))
    #expect(timed[0].quietFor == 0)
    #expect(timed[0].leftoverIDs.isEmpty)
    // The tab is closed: from then on the clock runs.
    server.clients = 0
    timed = Workloads.timed([server], lastBusy: &lastBusy, now: start.addingTimeInterval(7_500))
    #expect(timed[0].quietFor == 300)
    timed = Workloads.timed([server], lastBusy: &lastBusy, now: start.addingTimeInterval(7_800))
    #expect(timed[0].leftoverIDs == ["server:/w"])
}

@Test func aWorkloadCarriesThePortsAndClientsOfItsServers() {
    func server(_ root: String, ports: [Int], clients: Int) -> Cause {
        Cause(id: "server:\(root)", kind: .server, title: "Dev server", detail: "", anchorPID: 1, pids: [1],
              repo: RepoInfo(root: root, project: "shop", branch: "main", isWorktree: false), agentName: nil, appPath: nil,
              footprint: gb, cpuPercent: 0, diskWritePerSec: 0, ports: ports, clients: clients)
    }
    let workloads = Workloads.group([server("/a", ports: [3001, 3000], clients: 2), server("/b", ports: [], clients: 0)])
    #expect(workloads.first { $0.id == "work:/a" }?.ports == [3000, 3001])
    #expect(workloads.first { $0.id == "work:/b" }?.ports == [])
    #expect(workloads.first { $0.id == "work:/a" }?.clients == 2)
    #expect(workloads.first { $0.id == "work:/b" }?.clients == 0)
}

/// The real thing: this process listens, connects to itself and looks itself up.
@Test func aListeningPortAndTheConnectionsToItAreFound() throws {
    let listener = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(listener) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) } }
    try #require(bound == 0 && listen(listener, 4) == 0)
    var length = size
    _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) } }
    let port = Int(UInt16(bigEndian: address.sin_port))

    var sockets = Sys.tcpSockets(getpid())
    #expect(sockets.listening.contains(port))
    #expect(!sockets.connected.contains(port))

    let client = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(client) }
    let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, size) } }
    try #require(connected == 0)
    let accepted = accept(listener, nil, nil)
    defer { close(accepted) }
    try #require(accepted >= 0)

    sockets = Sys.tcpSockets(getpid())
    // The accepted end has the listening port as its own; the connecting end has a port of its own.
    #expect(sockets.connected.filter { $0 == port }.count == 1)
    #expect(sockets.connected.count >= 2)
}

@Test func quietTimeRunsFromTheLastBusySample() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var lastBusy: [String: Date] = [:]
    var busy = Workload(id: "a", title: "a", footprint: 0, cpuPercent: 40)
    var idle = Workload(id: "b", title: "b", footprint: 0, cpuPercent: 0.3)
    var timed = Workloads.timed([busy, idle], lastBusy: &lastBusy, now: start)
    // Nobody knows how long something was quiet before the first look at it.
    #expect(timed.map(\.quietFor) == [0, 0])
    timed = Workloads.timed([busy, idle], lastBusy: &lastBusy, now: start.addingTimeInterval(600))
    #expect(timed.map(\.quietFor) == [0, 600])
    busy.cpuPercent = 1
    idle.cpuPercent = 30
    timed = Workloads.timed([busy, idle], lastBusy: &lastBusy, now: start.addingTimeInterval(900))
    #expect(timed.map(\.quietFor) == [300, 0])
    // One that went away and came back starts over.
    idle.cpuPercent = 0
    _ = Workloads.timed([idle], lastBusy: &lastBusy, now: start.addingTimeInterval(1_000))
    timed = Workloads.timed([busy, idle], lastBusy: &lastBusy, now: start.addingTimeInterval(1_200))
    #expect(timed.map(\.quietFor) == [0, 300])
}

@Test func severalWorkloadsAreSummedUpByWhatTheyAre() {
    let agent = Workload(id: "work:a", title: "shop", footprint: gb, cpuPercent: 9, agentIDs: ["agent:1"], buildIDs: ["build:2"],
                         browserIDs: ["browser:3", "browser:4"], serverIDs: ["server:a"])
    let server = Workload(id: "work:b", title: "blog", footprint: gb, cpuPercent: 0, serverIDs: ["server:b"], quietFor: 600)
    let left = Workload(id: "work:c", title: "docs", footprint: gb, cpuPercent: 0, serverIDs: ["server:c", "server:d"], quietFor: 2 * 3_600)
    let browser = Workload(id: "work:d", title: "Test browser", footprint: gb, cpuPercent: 0, browserIDs: ["browser:5"])
    #expect(Workloads.summary(of: [agent, server]) == "1 agent, 1 build, 2 dev servers, 2 test browsers")
    // Servers nothing has used for an hour are the ones to end, so they lead.
    #expect(Workloads.summary(of: [agent, server, left]) == "2 dev servers idle for 2 h, 1 agent, 1 build, 2 dev servers, 2 test browsers")
    #expect(Workloads.title(of: [agent, server], besideOthers: false) == "Agents and servers")
    #expect(Workloads.title(of: [agent, server], besideOthers: true) == "Other agents and servers")
    #expect(Workloads.title(of: [server, left, browser], besideOthers: false) == "Dev servers")
    #expect(Workloads.title(of: [browser], besideOthers: true) == "Other test browsers")
}

@Test func aServersLineSaysWhereItAnswersHowLongItHasRunAndWhoIsConnected() {
    var work = Workload(id: "work:/w", title: "shop", footprint: gb, cpuPercent: 0, serverIDs: ["server:/w"], ports: [3000],
                        clients: 2, serverAge: 2 * 86_400 + 9 * 3_600)
    #expect(work.serverLine == "2 connected · port 3000 · up 2 d 9 h")
    work.clients = 0
    #expect(work.serverLine == "Nothing connected · port 3000 · up 2 d 9 h")
    work.quietFor = 7_200
    #expect(work.serverLine == "Idle for 2 h · port 3000 · up 2 d 9 h")
    work.ports = []
    work.serverAge = 20
    #expect(work.serverLine == "Idle for 2 h")
    #expect(HistoryEvent(at: Date(), kind: .ended, subject: "shop", seconds: 7_200, bytes: gb, note: "nothing connected for 2 h").what
        == "Dev server ended, held 1.0 GB · nothing connected for 2 h")
    var settings = HeadroomSettings()
    #expect(!settings.endsServers)
    #expect(settings.endServersAfter == 7_200)
    settings.autoEndServers = true
    #expect(settings.endsServers)
}

@Test func serversFollowWhatTheirT3ThreadIsDoing() {
    // An agent's session still open beside a server nothing has been connected to for 20 minutes.
    let withAgent = Workload(id: "work:/w", title: "shop", footprint: 0, cpuPercent: 0, agentIDs: ["agent"],
                             serverIDs: ["server"], ports: [3000], quietFor: 1_200)
    #expect(!withAgent.serversMayEnd(after: 7_200, threads: nil))
    #expect(!withAgent.serversMayEnd(after: 7_200, threads: .open))
    #expect(withAgent.serversMayEnd(after: 7_200, threads: .settled))
    // No agent and quiet for three hours: the rule's own time, unless a thread is working.
    let alone = Workload(id: "work:/v", title: "blog", footprint: 0, cpuPercent: 0, serverIDs: ["server"], ports: [4000],
                         quietFor: 10_800)
    #expect(alone.serversMayEnd(after: 7_200, threads: .unknown))
    #expect(!alone.serversMayEnd(after: 7_200, threads: .working))
    // Settled, but a page was open five minutes ago.
    var recent = withAgent
    recent.quietFor = 300
    #expect(!recent.serversMayEnd(after: 7_200, threads: .settled))
}

@Test func simulatorsGoSoonerWhileNoT3ThreadIsWorking() {
    #expect(Simulators.shutAfter(14_400, agentsWorking: false) == 1_800)
    #expect(Simulators.shutAfter(14_400, agentsWorking: true) == 14_400)
    #expect(Simulators.shutAfter(14_400, agentsWorking: nil) == 14_400)
    // A rule set shorter than half an hour keeps its own time.
    #expect(Simulators.shutAfter(600, agentsWorking: false) == 600)
}
