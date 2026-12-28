import Foundation
import Testing
@testable import HeadroomCore

@Suite struct HeatTests {
    func snapshot(watts: Double?, build: Double, app: Double = 2) -> Snapshot {
        let system = SystemStats(timestamp: Date(timeIntervalSince1970: 1_800_000_000), cores: 18, physicalMemory: 24, usedMemory: 12, appMemory: 1,
                                 wiredMemory: 1, compressedMemory: 1, cachedFiles: 1, freeMemoryPercent: 50, pressure: .normal, swapUsed: 0,
                                 swapTotal: 0, swapInPerSec: 0, swapOutPerSec: 0, cpuUser: 0.3, cpuSystem: 0.1, loadAverage: 4,
                                 diskReadPerSec: 0, diskWritePerSec: 0, diskWrittenSinceBoot: 0, uptime: 1, diskFree: 1, diskTotal: 2,
                                 watts: watts, temperature: watts.map { _ in 90 }, fan: watts.map { _ in 0.5 })
        let repo = RepoInfo(root: "/w/x", project: "app", branch: "feat/x", isWorktree: true)
        func cause(_ id: String, _ kind: CauseKind, _ title: String, _ watts: Double, repo: RepoInfo? = nil) -> Cause {
            Cause(id: id, kind: kind, title: title, detail: "", anchorPID: 1, pids: [1], repo: repo, agentName: nil, appPath: nil,
                  footprint: 1, cpuPercent: 1, diskWritePerSec: 0, watts: watts)
        }
        return Snapshot(system: system, causes: [
            cause("app:mail", .app, "Mail", app), cause("proc:mds", .system, "mds", 3),
            cause("build:1", .build, "Swift build", build, repo: repo), cause("browser:2", .browser, "Test browser", 1, repo: repo),
        ], findings: [], topProcesses: [])
    }

    @Test func aCheckoutsWorkIsOneSourceAndMacOSIsLeftOver() {
        let snapshot = snapshot(watts: 40, build: 11)
        #expect(snapshot.heatSources().map(\.title) == ["app · feat/x", "Mail"])
        #expect(snapshot.heatSources().first?.watts == 12)
        #expect(snapshot.unnamedWatts == 26)
        #expect(snapshot.system.heatLine == "40 W · 90 °C · fans 50%")
        #expect(self.snapshot(watts: nil, build: 1).unnamedWatts == nil)
        #expect(self.snapshot(watts: nil, build: 1).system.heatLine == nil)
        // The two are not read at the same instant, so named watts can come out above the total.
        #expect(self.snapshot(watts: 5, build: 11).unnamedWatts == 0)
    }

    @Test func sourcesAreAveragedOverSeveralSamples() {
        let sources = HeatSource.averaged([snapshot(watts: 40, build: 11), snapshot(watts: 40, build: 3)])
        #expect(sources.map(\.title) == ["app · feat/x", "Mail"])
        #expect(sources.map(\.watts) == [8, 2])
        #expect(HeatSource.averaged([]).isEmpty)
        #expect(snapshot(watts: 40, build: 11).running(by: .watts).map(\.title) == ["app · feat/x", "mds", "Mail"])
    }

    @Test func aDayIsJudgedByItsAverageAndItsHotMinutes() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func row(_ watts: Double?, _ celsius: Double?) throws -> MinuteRow {
            var row = try #require(MinuteRow(minute: start, snapshots: [snapshot(watts: watts, build: 1)]))
            row.temperature = celsius
            return row
        }
        let day = try #require(HeatDay([row(60, 91), row(40, 80), row(20, 60), row(nil, nil)]))
        #expect(day.averageWatts == 40)
        #expect(day.hotSeconds == 120)
        #expect(day.minutes == 3)
        #expect(day.line == "40 W on average · hot for 2 min")
        #expect(try HeatDay([row(nil, nil)]) == nil)
    }

    @Test func aMinuteKeepsItsAverageHeatAndWhoMadeIt() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let row = try #require(MinuteRow(minute: start, snapshots: [snapshot(watts: 40, build: 11, app: 0.5), snapshot(watts: 60, build: 0, app: 0.5)]))
        #expect(row.watts == 50)
        #expect(row.temperature == 90)
        #expect(row.heat == ["app · feat/x: 6.5 W"]) // Mail stayed under a watt.
        #expect(MinuteRow(minute: start, snapshots: [snapshot(watts: nil, build: 1)])?.watts == nil)
    }

    @Test func heatSurvivesTheDatabaseAndOldFilesAreUpgraded() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-heat-\(UUID().uuidString).sqlite")
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) } }
        let old = Subprocess.run("/usr/bin/sqlite3", [file.path, """
            CREATE TABLE minutes (minute INTEGER PRIMARY KEY, memory_used REAL, swap_used_gb REAL, swap_mbps REAL, cpu_user REAL,
            cpu_kernel REAL, disk_free_gb REAL, disk_io_mbps REAL, pressure INTEGER, builds INTEGER, findings TEXT, top TEXT);
            INSERT INTO minutes VALUES (1800000000, 0.5, 1, 0, 0.3, 0.1, 98, 12, 0, 1, '[]', '["Mail: 1 GB, 2% CPU"]');
            """], timeout: 10)
        #expect(old.succeeded)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let history = try #require(History(file: file))
        let new = MinuteRow(minute: start.addingTimeInterval(60), memoryUsed: 0.5, swapUsedGB: 1, swapMBps: 0, cpuUser: 0.3, cpuKernel: 0.1,
                            diskFreeGB: 98, diskIOMBps: 12, pressure: 0, builds: 1, findings: [], top: [],
                            watts: 61.5, temperature: 93, fan: 0.65, heat: ["app · feat/x: 12 W"])
        history.record(new)
        let rows = history.rows(since: start)
        #expect(rows.count == 2)
        #expect(rows.first?.top == ["Mail: 1 GB, 2% CPU"])
        #expect(rows.first?.watts == nil)
        #expect(rows.last == new)
        let lines = AskPrompt.minutes(rows, TimeZone(identifier: "UTC")!)
        #expect(!lines[0].contains("heat"))
        #expect(lines[1].contains("heat 62/93/65"))
        #expect(lines[1].contains("hot: app · feat/x: 12 W"))
    }

    @Test func sensorKeysAreFoundByPrefix() {
        let names = ["#KEY", "F0Ac", "PSTR", "TB0T", "Tp00", "Tp0C", "Tpx1", "Ts0P", "zETM"].map(Sensors.code)
        let find = { (prefix: String) in Sensors.codes(prefix: prefix, count: UInt32(names.count)) { names[Int($0)] } }
        #expect(find("Tp") == ["Tp00", "Tp0C", "Tpx1"].map(Sensors.code))
        #expect(find("Te").isEmpty)
        #expect(find("zE").count == 1)
    }

    @Test func sensorValuesAreDecoded() {
        let bytes = withUnsafeBytes(of: Float32(44.5)) { Array($0) } + [0, 0, 0, 0]
        #expect(Sensors.decode(bytes, type: Sensors.code("flt ")) == 44.5)
        #expect(Sensors.decode([2, 0, 0, 0], type: Sensors.code("ui8 ")) == 2)
        #expect(Sensors.decode([2, 0, 0, 0], type: Sensors.code("hex_")) == nil)
    }

    /// A process's watts come from real counters: one that works draws more than one that sleeps.
    @Test func aBusyProcessDrawsPower() async throws {
        let busy = Process()
        busy.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        busy.standardOutput = FileHandle.nullDevice
        try busy.run()
        defer { busy.terminate() }
        let monitor = Monitor()
        _ = await monitor.sample(sensing: false)
        try await Task.sleep(for: .seconds(1))
        let processes = await monitor.sample(topCount: .max, sensing: false).topProcesses
        #expect(try #require(processes.first { $0.pid == busy.processIdentifier }).watts > 0.05)
    }
}
