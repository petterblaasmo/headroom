import Foundation
import Testing
@testable import HeadroomCore

private let gb: UInt64 = 1_073_741_824

func stats(pressure: MemoryPressure = .normal, swapUsed: UInt64 = 0, swapRate: Double = 0, diskFree: UInt64 = 500 * gb,
           written: UInt64 = 10 * gb, uptime: TimeInterval = 86_400) -> SystemStats {
    SystemStats(timestamp: Date(), cores: 18, physicalMemory: 24 * gb, usedMemory: 20 * gb, appMemory: 10 * gb,
                wiredMemory: 8 * gb, compressedMemory: 2 * gb, cachedFiles: gb, freeMemoryPercent: 25, pressure: pressure,
                swapUsed: swapUsed, swapTotal: 13 * gb, swapInPerSec: swapRate / 2, swapOutPerSec: swapRate / 2,
                cpuUser: 0.3, cpuSystem: 0.6, loadAverage: 70, diskReadPerSec: 0, diskWritePerSec: 0,
                diskWrittenSinceBoot: written, uptime: uptime, diskFree: diskFree, diskTotal: 1_000 * gb)
}

func build(_ pid: Int32, memory: UInt64 = 4 * gb, agent: String? = "claude") -> Cause {
    Cause(id: "build:\(pid)", kind: .build, title: "Swift build", detail: "Lun · branch-\(pid)", anchorPID: pid, pids: [pid],
          repo: nil, agentName: agent, appPath: nil, footprint: memory, cpuPercent: 400, diskWritePerSec: 0)
}

@Test func calmMachineHasNoFindings() {
    #expect(Detectors.findings(system: stats(), causes: [build(1, memory: gb)], processes: []).isEmpty)
}

@Test func thrashingIsCritical() throws {
    let findings = Detectors.findings(system: stats(pressure: .critical, swapUsed: 12 * gb, swapRate: 400 * 1_048_576),
                                      causes: [build(1)], processes: [])
    let memory = try #require(findings.first { $0.id == "memory" })
    #expect(memory.severity == .critical)
    #expect(memory.title.hasPrefix("Swapping to disk"))
    #expect(memory.detail.contains("kernel"))
}

@Test func parallelAgentBuildsAreABuildStorm() throws {
    let causes = [build(100), build(200), build(300), build(400)]
    let findings = Detectors.findings(system: stats(pressure: .warning), causes: causes, processes: [])
    let storm = try #require(findings.first { $0.id == "build-storm" })
    #expect(storm.severity == .critical)
    #expect(storm.title == "4 builds running at once")
    #expect(storm.detail.contains("4 started by coding agents"))
    // Keep the oldest build running, suggest pausing the rest.
    #expect(storm.actions.compactMap(\.causeID) == ["build:400", "build:300", "build:200"])
}

@Test func twoBuildsOnACalmMachineIsOnlyAWarning() throws {
    let findings = Detectors.findings(system: stats(), causes: [build(1), build(2)], processes: [])
    #expect(try #require(findings.first { $0.id == "build-storm" }).severity == .warning)
}

@Test func stuckWebPageIsARunaway() throws {
    let mail = Cause(id: "app:/Applications/Lun Mail.app", kind: .app, title: "Lun Mail", detail: "", anchorPID: 37327,
                     pids: [37327, 37418], repo: nil, agentName: nil, appPath: "/Applications/Lun Mail.app",
                     footprint: gb, cpuPercent: 160, diskWritePerSec: 0)
    let page = ProcessSample(pid: 37418, ppid: 1, uid: getuid(), execName: "com.apple.WebKit.WebContent",
                             path: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent",
                             responsiblePID: 37327, cpuPercent: 157, cpuTime: 124_000, age: 180_000)
    let findings = Detectors.findings(system: stats(), causes: [mail], processes: [page])
    let runaway = try #require(findings.first { $0.id == "runaway-37418" })
    #expect(runaway.title == "A web page in Lun Mail is stuck at 157% CPU")
    #expect(runaway.actions.map(\.kind) == [.killProcess, .quitApp])
}

@Test func busyButYoungProcessIsNotARunaway() {
    let cause = Cause(id: "proc:x", kind: .other, title: "x", detail: "", anchorPID: 1, pids: [1], repo: nil, agentName: nil,
                      appPath: nil, footprint: 0, cpuPercent: 100, diskWritePerSec: 0)
    let busy = ProcessSample(pid: 1, ppid: 0, uid: getuid(), execName: "x", cpuPercent: 100, cpuTime: 500, age: 600)
    #expect(Detectors.findings(system: stats(), causes: [cause], processes: [busy]).isEmpty)
}

@Test func lowDiskAndSSDWear() {
    let findings = Detectors.findings(system: stats(diskFree: 60 * gb, written: 4_100 * gb, uptime: 2 * 86_400), causes: [], processes: [])
    #expect(findings.contains { $0.id == "disk-space" && $0.severity == .critical })
    #expect(findings.contains { $0.id == "ssd-wear" })
}
