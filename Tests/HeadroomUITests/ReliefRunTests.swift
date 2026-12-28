import Foundation
import HeadroomCore
import Testing
@testable import HeadroomUI

private let gb: UInt64 = 1_073_741_824

/// The whole way from a strained sample to a frozen process and back, on processes the test starts itself.
/// `Relief`'s own tests cover when to step in; this covers that the app then does it.
@MainActor
@Suite struct ReliefRunTests {
    @Test(.enabled(if: HeadroomSettings.load().stepsIn, "Make Room Automatically is switched off on this Mac"))
    func freezesTheHeaviestBuildAndLetsItGoWhenThereIsRoom() async throws {
        let heavy = try sleeper(), light = try sleeper()
        defer {
            for process in [heavy, light] {
                kill(process.processIdentifier, SIGCONT)
                process.terminate()
            }
        }
        let model = AppModel()
        // Nothing of this goes into the Mac's real history.
        model.recordsHistory = false
        model.actsInTests = true
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func sample(_ pressure: MemoryPressure) {
            now.addTimeInterval(3)
            let causes = [build(heavy.processIdentifier, memory: 5 * gb), build(light.processIdentifier, memory: 3 * gb)]
            model.considerRelief(Snapshot(system: stats(pressure, at: now), causes: causes, findings: [], topProcesses: []))
        }

        for _ in 0..<7 { sample(.warning) }
        #expect(model.holds.map(\.pids) == [[heavy.processIdentifier]])
        #expect(model.paused.values.map { $0 } == [[heavy.processIdentifier]])
        #expect(await settles(heavy, stopped: true))
        #expect(await settles(light, stopped: false))

        for _ in 0..<12 { sample(.normal) }
        #expect(model.holds.isEmpty)
        #expect(model.paused.isEmpty)
        #expect(await settles(heavy, stopped: false))
    }

    @Test func leavesProcessesAloneOutsideTheInstalledApp() async throws {
        let heavy = try sleeper(), light = try sleeper()
        defer { for process in [heavy, light] { process.terminate() } }
        let model = AppModel()
        model.recordsHistory = false
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<10 {
            now.addTimeInterval(3)
            let causes = [build(heavy.processIdentifier, memory: 5 * gb), build(light.processIdentifier, memory: 3 * gb)]
            model.considerRelief(Snapshot(system: stats(.warning, at: now), causes: causes, findings: [], topProcesses: []))
        }
        #expect(model.holds.isEmpty)
        #expect(model.paused.isEmpty)
        #expect(await settles(heavy, stopped: false))
    }
}

/// A process that does nothing, standing in for a build.
private func sleeper() throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["60"]
    try process.run()
    return process
}

/// Whether the process is stopped (or not) within a second: a signal takes a moment to show in its state.
private func settles(_ process: Process, stopped: Bool) async -> Bool {
    for _ in 0..<20 {
        if isStopped(process.processIdentifier) == stopped { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return false
}

private func isStopped(_ pid: Int32) -> Bool {
    let ps = Process()
    let pipe = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-o", "state=", "-p", "\(pid)"]
    ps.standardOutput = pipe
    guard (try? ps.run()) != nil else { return false }
    ps.waitUntilExit()
    let state = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return state.hasPrefix("T")
}

private func build(_ pid: Int32, memory: UInt64) -> Cause {
    Cause(id: "build:\(pid)", kind: .build, title: "Swift build", detail: "app · branch-\(pid)", anchorPID: pid, pids: [pid],
          repo: nil, agentName: "claude", appPath: nil, footprint: memory, cpuPercent: 400, diskWritePerSec: 0)
}

private func stats(_ pressure: MemoryPressure, at timestamp: Date) -> SystemStats {
    SystemStats(timestamp: timestamp, cores: 18, physicalMemory: 24 * gb, usedMemory: 20 * gb, appMemory: 10 * gb,
                wiredMemory: 8 * gb, compressedMemory: 2 * gb, cachedFiles: gb, freeMemoryPercent: 25, pressure: pressure,
                swapUsed: 0, swapTotal: 13 * gb, swapInPerSec: 0, swapOutPerSec: 0,
                cpuUser: 0.3, cpuSystem: 0.6, loadAverage: 70, diskReadPerSec: 0, diskWritePerSec: 0,
                diskWrittenSinceBoot: 10 * gb, uptime: 86_400, diskFree: 500 * gb, diskTotal: 1_000 * gb)
}

/// A dev server nothing has used is ended, but only with the rule on and only after the time it gives.
@MainActor
@Test func endsAnUnusedServerOnlyWhenTheRuleSaysSo() async throws {
    let server = try sleeper()
    defer { server.terminate() }
    let pid = server.processIdentifier
    let model = AppModel()
    model.recordsHistory = false
    model.actsInTests = true
    let cause = Cause(id: "server:/w", kind: .server, title: "Dev server", detail: "", anchorPID: pid, pids: [pid], repo: nil,
                      agentName: nil, appPath: nil, footprint: gb, cpuPercent: 0, diskWritePerSec: 0, ports: [3000])
    var snapshot = Snapshot(system: stats(.normal, at: Date(timeIntervalSince1970: 1_800_000_000)), causes: [cause], findings: [],
                            topProcesses: [])
    snapshot.workloads = Workloads.group([cause])
    snapshot.workloads[0].quietFor = 3 * 3_600

    model.considerServers(snapshot, enabled: false, after: 7_200)
    model.considerServers(snapshot, enabled: true, after: 4 * 3_600)
    try await Task.sleep(for: .milliseconds(300))
    #expect(server.isRunning)

    model.considerServers(snapshot, enabled: true, after: 7_200)
    for _ in 0..<40 where server.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    #expect(!server.isRunning)
}

/// A simulator nobody uses is shut down, but only with the rule on, only after the time it gives, and once.
@MainActor
@Test func shutsDownAnUnusedSimulatorOnlyWhenTheRuleSaysSo() async throws {
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func add(_ id: String) { lock.withLock { ids.append(id) } }
        var all: [String] { lock.withLock { ids } }
    }
    let asked = Asked()
    let model = AppModel()
    model.recordsHistory = false
    model.actsInTests = true
    model.shutSimulator = { asked.add($0); return true }
    func simulator(_ id: String, apps: Int) -> Cause {
        Cause(id: "sim:\(id)", kind: .simulator, title: id, detail: "", anchorPID: 1, pids: [1], repo: nil, agentName: nil,
              appPath: nil, footprint: 3 * gb, cpuPercent: 0, diskWritePerSec: 0, clients: apps, quietFor: apps > 0 ? 0 : 5 * 3_600)
    }
    let snapshot = Snapshot(system: stats(.normal, at: Date(timeIntervalSince1970: 1_800_000_000)),
                            causes: [simulator("LEFT", apps: 0), simulator("USED", apps: 1)], findings: [], topProcesses: [])

    model.considerSimulators(snapshot, enabled: false, after: 14_400)
    model.considerSimulators(snapshot, enabled: true, after: 8 * 3_600)
    try await Task.sleep(for: .milliseconds(200))
    #expect(asked.all.isEmpty)

    model.considerSimulators(snapshot, enabled: true, after: 14_400)
    model.considerSimulators(snapshot, enabled: true, after: 14_400)
    for _ in 0..<40 where asked.all.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(asked.all == ["LEFT"])
}

/// The whole way from a hot sample to a compiler at background priority and back, on a process the test starts.
@MainActor
@Test func slowsABuildWhileHotAndGivesItItsSpeedBack() async throws {
    let compiler = try sleeper()
    defer { compiler.terminate() }
    let pid = compiler.processIdentifier
    let model = AppModel()
    model.recordsHistory = false
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func sample(_ celsius: Double, _ mode: HeatMode) {
        now.addTimeInterval(3)
        var system = stats(.normal, at: now)
        system.temperature = celsius
        var cause = build(pid, memory: gb)
        cause.watts = 9
        cause.compilingPIDs = [pid]
        model.considerCooling(Snapshot(system: system, causes: [cause], findings: [], topProcesses: []), mode: mode)
    }
    for _ in 0..<12 { sample(95, .balanced) }
    #expect(model.slowed.isEmpty) // Not the installed app.

    model.actsInTests = true
    for _ in 0..<12 { sample(95, .balanced) }
    #expect(model.slowed.map(\.id) == ["work:build:\(pid)"])
    #expect(priority(pid) == 4)
    for _ in 0..<30 { sample(60, .balanced) }
    #expect(model.slowed.isEmpty)
    #expect(priority(pid) > 4)

    sample(60, .cool)
    #expect(priority(pid) == 4)
    sample(60, .fast)
    #expect(priority(pid) > 4)
}

/// A dev server that a slowed command starts is born slowed, and nothing else would give it its speed back.
@MainActor
@Test func whatASlowedCommandStartsAndIsNoTestGetsItsFullSpeed() async throws {
    let shell = Process()
    let pipe = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "read x; sleep 30 & echo $!; wait"]
    let input = Pipe()
    shell.standardInput = input
    shell.standardOutput = pipe
    try shell.run()
    defer { shell.terminate() }
    let command = shell.processIdentifier
    let model = AppModel()
    model.recordsHistory = false
    model.actsInTests = true
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func sample(server: Int32? = nil) {
        now.addTimeInterval(3)
        var system = stats(.normal, at: now)
        system.temperature = 95
        func cause(_ id: String, _ kind: CauseKind, _ pid: Int32) -> Cause {
            Cause(id: id, kind: kind, title: id, detail: "", anchorPID: pid, pids: [pid], repo: nil, agentName: "claude", appPath: nil,
                  footprint: 1, cpuPercent: 90, diskWritePerSec: 0, watts: 5)
        }
        model.considerCooling(Snapshot(system: system, causes: [cause("check:1", .check, command)] + (server.map { [cause("server:1", .server, $0)] } ?? []),
                                       findings: [], topProcesses: []), mode: .balanced)
    }
    for _ in 0..<12 { sample() }
    #expect(priority(command) == 4)
    input.fileHandleForWriting.write(Data("go\n".utf8))
    let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
    let server = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    defer { kill(server, SIGTERM) }
    #expect(priority(server) == 4)
    sample(server: server)
    #expect(priority(server) > 4)
    #expect(priority(command) == 4)
    // Also what it started after the last sample, which no list knows.
    var swept = 0
    model.sweepAll = { swept += 1 }
    model.stopCooling()
    #expect(priority(command) > 4)
    #expect(swept == 1)
    sample()
    #expect(swept == 1)
}

/// The scheduler's priority as `ps` shows it: 4 in the background, 31 for an ordinary process.
private func priority(_ pid: Int32) -> Int {
    let ps = Process()
    let pipe = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-o", "pri=", "-p", "\(pid)"]
    ps.standardOutput = pipe
    guard (try? ps.run()) != nil else { return -1 }
    ps.waitUntilExit()
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return Int(text.trimmingCharacters(in: CharacterSet(charactersIn: "T \n"))) ?? -1
}
