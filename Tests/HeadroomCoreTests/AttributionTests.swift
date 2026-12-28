import Foundation
import Testing
@testable import HeadroomCore

private let worktree = "/Users/me/.t3/worktrees/Acme/t3-0a1b2c3d"
private let repo = RepoInfo(root: worktree, project: "Acme", branch: "feat/export", isWorktree: true)
private let gb: UInt64 = 1_073_741_824

/// The process tree from the incident this app was built for: T3 Code runs a Claude agent,
/// the agent runs `swift build`, sourcekit-lsp runs its own index build, and Acme Mail has a stuck web page.
private func incidentTree() -> [ProcessSample] {
    [
        ProcessSample(pid: 1365, ppid: 1, execName: "T3 Code (Nightly)", path: "/Applications/T3 Code (Nightly).app/Contents/MacOS/T3 Code (Nightly)", footprint: gb),
        ProcessSample(pid: 1411, ppid: 1365, execName: "T3 Code (Nightly", path: "/Applications/T3 Code (Nightly).app/Contents/MacOS/T3 Code (Nightly)", responsiblePID: 1365, footprint: gb / 2),
        ProcessSample(pid: 15498, ppid: 1411, execName: "claude", path: "/Users/me/.local/share/claude/versions/2.1.339", responsiblePID: 1365, cwd: worktree, footprint: gb / 10, cpuPercent: 3),
        ProcessSample(pid: 18201, ppid: 15498, execName: "zsh", path: "/bin/zsh", responsiblePID: 1365),
        ProcessSample(pid: 18234, ppid: 18201, execName: "swift-build", path: "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-build", responsiblePID: 1365, args: ["swift-build", "-c", "release"], cwd: worktree, footprint: gb / 10),
        ProcessSample(pid: 19560, ppid: 18234, execName: "swift-frontend", path: "/x/swift-frontend", responsiblePID: 1365, footprint: 2 * gb, cpuPercent: 100),
        ProcessSample(pid: 19561, ppid: 18234, execName: "swift-frontend", path: "/x/swift-frontend", responsiblePID: 1365, footprint: 2 * gb, cpuPercent: 100),
        ProcessSample(pid: 19562, ppid: 19560, execName: "swift-plugin-server", path: "/x/swift-plugin-server", responsiblePID: 1365, footprint: gb / 10),
        ProcessSample(pid: 21351, ppid: 15498, execName: "sourcekit-lsp", path: "/x/sourcekit-lsp", responsiblePID: 1365, cwd: worktree, footprint: gb / 5),
        ProcessSample(pid: 25633, ppid: 21351, execName: "swift-build", path: "/x/swift-build", responsiblePID: 1365, args: ["swift-build", "--package-path", worktree], footprint: gb / 10),
        ProcessSample(pid: 25700, ppid: 25633, execName: "swift-frontend", path: "/x/swift-frontend", responsiblePID: 1365, footprint: gb, cpuPercent: 90),
        ProcessSample(pid: 37327, ppid: 1, execName: "AcmeMail", path: "/Applications/Acme Mail.app/Contents/MacOS/AcmeMail", footprint: gb / 10),
        ProcessSample(pid: 37418, ppid: 1, execName: "com.apple.WebKit.WebContent", path: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent", responsiblePID: 37327, footprint: gb / 2, cpuPercent: 157, cpuTime: 124_000, age: 180_000),
        ProcessSample(pid: 168, ppid: 1, uid: 88, execName: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", footprint: gb),
    ]
}

private func causes(_ processes: [ProcessSample] = incidentTree()) -> [Cause] {
    Attribution.causes(processes: processes, repo: { $0.hasPrefix(worktree) ? repo : nil })
}

@Test func agentBuildGroupsItsWholeCompilerTree() throws {
    let build = try #require(causes().first { $0.id == "build:18234" })
    #expect(build.kind == .build)
    #expect(build.title == "Swift build")
    #expect(Set(build.pids) == [18234, 19560, 19561, 19562])
    #expect(build.footprint == gb / 10 + 4 * gb + gb / 10)
    #expect(build.agentName == "claude")
    #expect(build.detail == "Acme · feat/export · claude agent")
}

@Test func languageServerBuildIsLabelledAsIndexBuild() throws {
    let index = try #require(causes().first { $0.id == "build:25633" })
    #expect(index.title == "Swift index build")
    #expect(index.detail.contains("by sourcekit-lsp"))
    #expect(Set(index.pids) == [25633, 25700])
    let server = try #require(causes().first { $0.id == "lsp:21351" })
    #expect(server.pids == [21351])
}

@Test func agentShellsStayWithTheAgentNotTheHostApp() throws {
    let agent = try #require(causes().first { $0.id == "agent:15498" })
    #expect(Set(agent.pids) == [15498, 18201])
    #expect(agent.title == "Claude agent")
    let host = try #require(causes().first { $0.id.hasPrefix("app:") && $0.title == "T3 Code (Nightly)" })
    #expect(Set(host.pids) == [1365, 1411])
}

@Test func webKitServicesBelongToTheAppResponsibleForThem() throws {
    let mail = try #require(causes().first { $0.title == "Acme Mail" })
    #expect(mail.kind == .app)
    #expect(Set(mail.pids) == [37327, 37418])
    #expect(mail.anchorPID == 37327)
}

@Test func otherUsersProcessesAreSystem() throws {
    let windowServer = try #require(causes().first { $0.title == "WindowServer" })
    #expect(windowServer.kind == .system)
    #expect(!windowServer.isControllable)
}

@Test func nodeAgentsAreRecognisedByTheirScript() {
    let codex = ProcessSample(pid: 10, ppid: 1, execName: "node", args: ["node", "/opt/homebrew/bin/codex"])
    #expect(Known.agentName(codex) == "codex")
    let server = ProcessSample(pid: 11, ppid: 1, execName: "node", args: ["node", "server.js"])
    #expect(Known.agentName(server) == nil)
}

@Test func jsBuildsAreBuildDriversButDevServersAreNot() {
    let next = ProcessSample(pid: 10, ppid: 1, execName: "node", args: ["node", "/w/node_modules/.bin/next", "build"])
    #expect(Known.isBuildDriver(next))
    let tsc = ProcessSample(pid: 11, ppid: 1, execName: "node", args: ["node", "/w/node_modules/.bin/tsc", "-b"])
    // A type check stands in the line for checks.
    #expect(!Known.isBuildDriver(tsc))
    #expect(Known.checkWords(tsc) != nil)
    let dev = ProcessSample(pid: 12, ppid: 1, execName: "node", args: ["node", "/w/node_modules/.bin/next", "dev"])
    #expect(!Known.isBuildDriver(dev))
    // Turbopack's dev workers have "webpack-loaders" in their path.
    let worker = ProcessSample(pid: 13, ppid: 1, execName: "node",
                               args: ["node", "/w/.next/dev/build/chunks/pool_entry-[turbopack-node]_transforms_webpack-loaders_ts_x.js"])
    #expect(!Known.isBuildDriver(worker))
    let watch = ProcessSample(pid: 14, ppid: 1, execName: "node", args: ["node", "/w/node_modules/.bin/tsc", "--watch"])
    #expect(!Known.isBuildDriver(watch))
}

@Test func repoResolverReadsT3WorktreeLayout() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString)")
    let main = root.appendingPathComponent("Acme/.git/worktrees/t3-abc")
    let tree = root.appendingPathComponent(".t3/worktrees/Acme/t3-abc")
    try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tree.appendingPathComponent("Sources"), withIntermediateDirectories: true)
    try "ref: refs/heads/feat/export\n".write(to: main.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
    try "gitdir: \(main.path)\n".write(to: tree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: root) }

    let info = try #require(RepoResolver().resolve(tree.appendingPathComponent("Sources").path))
    #expect(info.project == "Acme")
    #expect(info.branch == "feat/export")
    #expect(info.isWorktree)
}

@Test func backgroundResolverNeverBlocksAndRemembersMisses() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("repo/.git"), withIntermediateDirectories: true)
    try "ref: refs/heads/main\n".write(to: root.appendingPathComponent("repo/.git/HEAD"), atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: root) }

    let resolver = RepoResolver(maxWait: 0)
    let path = root.appendingPathComponent("repo").path
    // The first call only starts the lookup.
    #expect(resolver.resolve(path) == nil)
    var info: RepoInfo?
    for _ in 0..<100 where info == nil {
        try await Task.sleep(for: .milliseconds(10))
        info = resolver.resolve(path)
    }
    #expect(info?.branch == "main")
    // Paths outside any repo are cached as misses too.
    #expect(RepoResolver().resolve("/") == nil)
}

@Test func boundedWaitGivesUpOnAStuckLookupAndStopsWaiting() {
    // Stands in for a read that waits on macOS's privacy prompt.
    let resolver = RepoResolver(maxWait: 0.2) { _ in
        Thread.sleep(forTimeInterval: 2)
        return nil
    }
    let started = Date()
    #expect(resolver.resolve("/a") == nil)
    // After one timeout it doesn't wait again.
    #expect(resolver.resolve("/b") == nil)
    #expect(resolver.resolve("/c") == nil)
    #expect(Date().timeIntervalSince(started) < 0.6)
}

private let device = "0D72F7AA-0000-4222-B671-52EA16409BA5"
private let runtime = "/Library/Developer/CoreSimulator/Volumes/iOS_23A/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS.simruntime/Contents/Resources/RuntimeRoot"

/// A booted simulator: its launchd, what iOS runs under it, and optionally an app someone installed.
private func simulatorTree(app: Bool, cpu: Double = 0.3) -> [ProcessSample] {
    var tree = [
        ProcessSample(pid: 500, ppid: 1, execName: "launchd_sim", path: "\(runtime)/sbin/launchd_sim",
                      args: ["launchd_sim", "/Users/me/Library/Developer/CoreSimulator/Devices/\(device)/data/var/run/launchd_bootstrap.plist"],
                      footprint: gb / 100, age: 90_000),
        ProcessSample(pid: 501, ppid: 500, execName: "SpringBoard", path: "\(runtime)/System/Library/CoreServices/SpringBoard.app/SpringBoard", footprint: gb / 4),
        ProcessSample(pid: 502, ppid: 500, execName: "backboardd", path: "\(runtime)/usr/libexec/backboardd", footprint: gb / 8),
    ]
    if app {
        tree.append(ProcessSample(pid: 503, ppid: 500, execName: "Notes",
                                  path: "/Users/me/Library/Developer/CoreSimulator/Devices/\(device)/data/Containers/Bundle/Application/AB12/Notes.app/Notes",
                                  footprint: gb / 2, cpuPercent: cpu))
    }
    return tree
}

@Test func aSimulatorIsOneCauseNamedAfterItsDevice() throws {
    let all = Attribution.causes(processes: incidentTree() + simulatorTree(app: false), repo: { _ in nil },
                                 simulator: { $0 == device ? "iPhone 17 Pro" : nil })
    let simulator = try #require(all.first { $0.kind == .simulator })
    #expect(simulator.id == "sim:\(device)")
    #expect(simulator.simulatorID == device)
    #expect(simulator.title == "iPhone 17 Pro simulator")
    #expect(simulator.pids == [500, 501, 502])
    #expect(simulator.footprint == gb / 100 + gb / 4 + gb / 8)
    #expect(simulator.clients == 0)
    #expect(simulator.detail == "No app open")
    #expect(simulator.age == 90_000)
    // Nothing of it is left among the loose processes.
    #expect(!all.contains { $0.kind != .simulator && !Set($0.pids).isDisjoint(with: [500, 501, 502]) })
}

@Test func anAppDoingSomethingMakesASimulatorInUseAndOneLeftOpenDoesNot() throws {
    let all = Attribution.causes(processes: simulatorTree(app: true, cpu: 6), repo: { _ in nil }, simulator: { _ in nil })
    let simulator = try #require(all.first)
    #expect(all.count == 1)
    #expect(simulator.title == "iOS simulator")
    #expect(simulator.clients == 1)
    #expect(simulator.detail == "Notes open")
    let left = try #require(Attribution.causes(processes: simulatorTree(app: true), repo: { _ in nil }, simulator: { _ in nil }).first)
    #expect(left.clients == 0)
    #expect(left.detail == "Notes open")
}

@Test func onlySimulatorsLeftLongEnoughCountAsUnused() {
    func simulator(_ id: String, apps: Int, quiet: TimeInterval) -> Cause {
        Cause(id: "sim:\(id)", kind: .simulator, title: id, detail: "", anchorPID: 1, pids: [1], repo: nil, agentName: nil,
              appPath: nil, footprint: gb, cpuPercent: 0, diskWritePerSec: 0, clients: apps, quietFor: quiet)
    }
    let system = SystemStats(timestamp: Date(), cores: 8, physicalMemory: 24 * gb, usedMemory: 12 * gb, appMemory: 0, wiredMemory: 0,
                             compressedMemory: 0, cachedFiles: 0, freeMemoryPercent: 50, pressure: .normal, swapUsed: 0, swapTotal: 0,
                             swapInPerSec: 0, swapOutPerSec: 0, cpuUser: 0, cpuSystem: 0, loadAverage: 1, diskReadPerSec: 0,
                             diskWritePerSec: 0, diskWrittenSinceBoot: 0, uptime: 1, diskFree: 1, diskTotal: 2)
    let snapshot = Snapshot(system: system, causes: [simulator("left", apps: 0, quiet: 7_200), simulator("new", apps: 0, quiet: 60),
                                                    simulator("used", apps: 1, quiet: 0)], findings: [], topProcesses: [])
    #expect(snapshot.simulators.count == 3)
    #expect(snapshot.unusedSimulators().map(\.id) == ["sim:left"])
    #expect(snapshot.unusedSimulators(after: 14_400).isEmpty)
    #expect(snapshot.causes[0].simulatorLine == "Unused for 2 h · just booted")
    #expect(HistoryEvent(at: Date(), kind: .shutDown, subject: "iPhone 17 simulator", seconds: 7_200, bytes: 3 * gb,
                         note: "unused for 2 h").what == "Shut down, held 3.0 GB · unused for 2 h")
}
