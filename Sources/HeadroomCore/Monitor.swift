import Darwin
import Foundation

/// Takes samples and turns counter deltas into rates. One instance per consumer.
public actor Monitor {
    public var thresholds: Thresholds

    private struct SystemCounters {
        var time: TimeInterval
        var swapIns: UInt64
        var swapOuts: UInt64
        var cpuTicks: [UInt32]
        var diskRead: UInt64
        var diskWritten: UInt64
    }

    private struct ProcessCounters {
        var cpuNanos: UInt64
        var energyNanojoules: UInt64
        var diskWritten: UInt64
    }

    private struct Details {
        var startTicks: UInt64
        var name: String
        var args: [String]?
        var cwd: String?
    }

    private var lastSystem: SystemCounters?
    private var lastProcesses: [pid_t: ProcessCounters] = [:]
    private var lastProcessTime: TimeInterval = 0
    private var details: [pid_t: Details] = [:]
    /// When each workload was last seen in use, to tell work from leftovers.
    private var lastBusy: [String: Date] = [:]
    /// When an installed app was last seen running in each simulator.
    private var simulatorsUsed: [String: Date] = [:]
    /// When something last happened in each test browser.
    private var browsersUsed: [String: Date] = [:]
    private let repos: RepoResolver
    /// Opened on the first sample that wants them; the build gate never does.
    private lazy var sensors = Sensors()

    /// `repoLookupWait` bounds how long a sample waits to learn which repo a process works in, which can
    /// take as long as macOS's privacy prompt for ~/Documents is up. The app passes 0 and never waits.
    public init(thresholds: Thresholds = Thresholds(), repoLookupWait: TimeInterval = 1) {
        self.thresholds = thresholds
        repos = RepoResolver(maxWait: repoLookupWait)
    }

    public func setThresholds(_ thresholds: Thresholds) {
        self.thresholds = thresholds
    }

    /// A full snapshot. Rates are zero on the first call; call again after a second or more.
    public func sample(topCount: Int = 40, sensing: Bool = true) -> Snapshot {
        var system = sampleSystem()
        if sensing, let reading = sensors?.read(at: system.timestamp) {
            system.watts = reading.watts
            system.temperature = reading.temperature
            system.fan = reading.fan
        }
        let processes = sampleProcesses()
        var causes = Attribution.causes(processes: processes, repo: { [repos] in repos.resolve($0) })
        let ages = Dictionary(processes.map { ($0.pid, $0.age) }, uniquingKeysWith: { first, _ in first })
        for index in causes.indices where causes[index].kind == .server {
            causes[index].age = causes[index].pids.compactMap { ages[$0] }.max() ?? 0
            let sockets = causes[index].pids.map(Sys.tcpSockets)
            let ports = sockets.reduce(into: Set<Int>()) { $0.formUnion($1.listening) }
            causes[index].ports = ports.sorted()
            causes[index].clients = sockets.reduce(0) { $0 + $1.connected.filter(ports.contains).count }
        }
        var used: [String: Date] = [:]
        for index in causes.indices where causes[index].kind == .simulator {
            let id = causes[index].id
            let since = causes[index].clients > 0 ? system.timestamp : simulatorsUsed[id] ?? system.timestamp
            used[id] = since
            causes[index].quietFor = system.timestamp.timeIntervalSince(since)
        }
        simulatorsUsed = used
        used = [:]
        for index in causes.indices where causes[index].kind == .browser {
            let id = causes[index].id
            let since = causes[index].cpuPercent >= TestBrowsers.busyCPU ? system.timestamp : browsersUsed[id] ?? system.timestamp
            used[id] = since
            causes[index].quietFor = system.timestamp.timeIntervalSince(since)
        }
        browsersUsed = used
        let findings = Detectors.findings(system: system, causes: causes, processes: processes, thresholds: thresholds)
        let top = processes.sorted { $0.footprint > $1.footprint }.prefix(topCount)
        let hosts = Attribution.agentHostIDs(causes: causes, processes: processes)
        return Snapshot(system: system, causes: causes, findings: findings, topProcesses: Array(top), agentHostIDs: hosts.sorted(),
                        workloads: Workloads.timed(Workloads.group(causes), lastBusy: &lastBusy, now: system.timestamp))
    }

    /// Only what the build gate needs: no per-process rates, so no warm-up sample.
    public func quickSample() -> Snapshot { sample(topCount: 0, sensing: false) }

    /// How much a counter has grown. The disk's is a sum over every disk, so it drops when one is taken out or a
    /// disk image is closed; nothing is known about that moment.
    static func gain(_ now: UInt64, _ before: UInt64) -> Double { now >= before ? Double(now - before) : 0 }

    private func sampleSystem() -> SystemStats {
        let now = ProcessInfo.processInfo.systemUptime
        let vm = Sys.vmStatistics()
        let page = Sys.pageSize
        let swap = Sys.swapUsage()
        let ticks = Sys.cpuTicks() ?? [0, 0, 0, 0]
        let disk = Sys.diskBytes()
        let space = Sys.diskSpace()

        let internalPages = UInt64(vm?.internal_page_count ?? 0)
        let purgeable = UInt64(vm?.purgeable_count ?? 0)
        let external = UInt64(vm?.external_page_count ?? 0)
        let wired = UInt64(vm?.wire_count ?? 0) * page
        let compressed = UInt64(vm?.compressor_page_count ?? 0) * page
        let app = internalPages > purgeable ? (internalPages - purgeable) * page : 0

        let counters = SystemCounters(time: now, swapIns: UInt64(vm?.swapins ?? 0), swapOuts: UInt64(vm?.swapouts ?? 0),
                                      cpuTicks: ticks, diskRead: disk.read, diskWritten: disk.written)
        var swapIn = 0.0, swapOut = 0.0, user = 0.0, system = 0.0, read = 0.0, write = 0.0
        if let last = lastSystem, now - last.time > 0.2 {
            let dt = now - last.time
            swapIn = Self.gain(counters.swapIns, last.swapIns) * Double(page) / dt
            swapOut = Self.gain(counters.swapOuts, last.swapOuts) * Double(page) / dt
            let delta = zip(ticks, last.cpuTicks).map { Double($0 &- $1) }
            let total = max(delta.reduce(0, +), 1)
            user = (delta[0] + delta[3]) / total
            system = delta[1] / total
            read = Self.gain(counters.diskRead, last.diskRead) / dt
            write = Self.gain(counters.diskWritten, last.diskWritten) / dt
        }
        lastSystem = counters

        let boot = Sys.bootTime()
        return SystemStats(
            timestamp: Date(),
            cores: Sys.cores,
            physicalMemory: Sys.physicalMemory,
            usedMemory: app + wired + compressed,
            appMemory: app,
            wiredMemory: wired,
            compressedMemory: compressed,
            cachedFiles: (external + purgeable) * page,
            freeMemoryPercent: Int(Sys.memoryFreePercent()),
            pressure: MemoryPressure(level: Sys.pressureLevel()),
            swapUsed: swap.xsu_used,
            swapTotal: swap.xsu_total,
            swapInPerSec: swapIn,
            swapOutPerSec: swapOut,
            cpuUser: user,
            cpuSystem: system,
            loadAverage: Sys.loadAverage(),
            diskReadPerSec: read,
            diskWritePerSec: write,
            diskWrittenSinceBoot: disk.written,
            uptime: Date().timeIntervalSince(boot),
            diskFree: space.free,
            diskTotal: space.total
        )
    }

    private func sampleProcesses() -> [ProcessSample] {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastProcessTime > 0 ? now - lastProcessTime : 0
        let nowTicks = mach_absolute_time()
        var samples: [ProcessSample] = []
        var counters: [pid_t: ProcessCounters] = [:]
        let pids = Sys.allPIDs()
        samples.reserveCapacity(pids.count)

        for pid in pids {
            guard let bsd = Sys.bsdInfo(pid) else { continue }
            let usage = Sys.rusage(pid)
            let cpuNanos = usage.map { UInt64(Double($0.ri_user_time + $0.ri_system_time) * Sys.nanosPerTick) } ?? 0
            let written = usage?.ri_diskio_byteswritten ?? 0
            let energy = usage?.ri_energy_nj ?? 0
            let startTicks = usage?.ri_proc_start_abstime ?? 0
            let age = startTicks > 0 && nowTicks > startTicks ? Double(nowTicks - startTicks) * Sys.nanosPerTick / 1e9 : 0
            var cpuPercent = 0.0
            var writeRate = 0.0
            var watts = 0.0
            if dt > 0, let last = lastProcesses[pid], cpuNanos >= last.cpuNanos {
                cpuPercent = Double(cpuNanos - last.cpuNanos) / (dt * 1e9) * 100
                writeRate = written >= last.diskWritten ? Double(written - last.diskWritten) / dt : 0
                watts = energy >= last.energyNanojoules ? Double(energy - last.energyNanojoules) / 1e9 / dt : 0
            } else if dt > 0, age <= dt {
                // Started since the last sample, as most of a build's compilers have: all it used, it used now.
                watts = Double(energy) / 1e9 / dt
            }
            counters[pid] = ProcessCounters(cpuNanos: cpuNanos, energyNanojoules: energy, diskWritten: written)

            // Self-updating CLIs (claude) exec a file named after their version, e.g. "2.1.339".
            let versionNamed = bsd.name.first?.isNumber ?? false
            var info = details[pid]
            if info == nil || info?.startTicks != startTicks {
                let args = versionNamed || Known.wantsDetails(bsd.name) ? Sys.arguments(pid) : nil
                let name = versionNamed ? args?.first.map { ($0 as NSString).lastPathComponent } ?? bsd.name : bsd.name
                let wants = Known.wantsDetails(name)
                info = Details(startTicks: startTicks, name: name,
                               args: wants ? args ?? Sys.arguments(pid) : nil,
                               cwd: wants ? Sys.cwd(pid) : nil)
                details[pid] = info
            }
            samples.append(ProcessSample(
                pid: pid, ppid: bsd.ppid, uid: bsd.uid, execName: info?.name ?? bsd.name, path: Sys.path(pid),
                responsiblePID: Sys.responsiblePID(pid), args: info?.args, cwd: info?.cwd,
                footprint: usage?.ri_phys_footprint ?? 0, cpuPercent: cpuPercent,
                cpuTime: Double(cpuNanos) / 1e9, age: age, diskWritePerSec: writeRate, watts: watts
            ))
        }

        lastProcesses = counters
        lastProcessTime = now
        let alive = Set(pids)
        details = details.filter { alive.contains($0.key) }
        return samples
    }
}
