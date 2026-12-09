import Darwin
import Foundation
import HeadroomCore

/// A made-up snapshot shaped like the 2026-12-09 incident, for screenshots that must not show real
/// process, project or branch names.
public enum Demo {
    static let gb: UInt64 = 1_073_741_824

    public static func snapshot(at date: Date = Date()) -> Snapshot {
        let system = SystemStats(
            timestamp: date, cores: 18, physicalMemory: 24 * gb, usedMemory: 23 * gb, appMemory: 13 * gb,
            wiredMemory: 8 * gb + gb / 2, compressedMemory: 8 * gb + gb * 7 / 10, cachedFiles: gb / 2, freeMemoryPercent: 9,
            pressure: .critical, swapUsed: 12 * gb + gb / 5, swapTotal: 13 * gb + gb / 3,
            swapInPerSec: 190 * 1_048_576, swapOutPerSec: 210 * 1_048_576, cpuUser: 0.37, cpuSystem: 0.6, loadAverage: 70,
            diskReadPerSec: 300 * 1_048_576, diskWritePerSec: 180 * 1_048_576, diskWrittenSinceBoot: 4_100 * gb,
            uptime: 2 * 86_400 + 9_000, diskFree: 98 * gb, diskTotal: 926 * gb)

        func repo(_ branch: String) -> RepoInfo {
            RepoInfo(root: "/Users/you/.t3/worktrees/my-app/\(branch)", project: "my-app", branch: branch, isWorktree: true)
        }
        func build(_ pid: Int32, _ branch: String, _ memory: UInt64, agent: Bool = true) -> Cause {
            Cause(id: "build:\(pid)", kind: .build, title: "Swift build",
                  detail: "my-app · \(branch)" + (agent ? " · claude agent" : ""), anchorPID: pid,
                  pids: Array(pid...(pid + 14)), repo: repo(branch), agentName: agent ? "claude" : nil, appPath: nil,
                  footprint: memory, cpuPercent: 420, diskWritePerSec: 0)
        }
        let mail = Cause(id: "app:/System/Applications/Mail.app", kind: .app, title: "Mail", detail: "5 processes",
                         anchorPID: 900, pids: [900, 901], repo: nil, agentName: nil, appPath: "/System/Applications/Mail.app",
                         footprint: gb + gb / 2, cpuPercent: 160, diskWritePerSec: 0)
        let causes = [
            build(100, "feat/search", 5 * gb + gb / 2),
            build(200, "feat/offline-sync", 4 * gb + gb / 3),
            build(300, "fix/login-redirect", 4 * gb),
            Cause(id: "build:400", kind: .build, title: "Swift index build", detail: "my-app · feat/search · by sourcekit-lsp",
                  anchorPID: 400, pids: Array(400...405), repo: repo("feat/search"), agentName: "claude", appPath: nil,
                  footprint: 3 * gb + gb / 2, cpuPercent: 300, diskWritePerSec: 0),
            mail,
            Cause(id: "proc:WindowServer", kind: .system, title: "WindowServer", detail: "macOS", anchorPID: 168, pids: [168],
                  repo: nil, agentName: nil, appPath: nil, footprint: gb + gb / 3, cpuPercent: 23, diskWritePerSec: 0),
        ]
        let page = ProcessSample(pid: 901, ppid: 1, uid: getuid(), execName: "com.apple.WebKit.WebContent",
                                 path: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent",
                                 responsiblePID: 900, footprint: gb, cpuPercent: 157, cpuTime: 123_400, age: 180_000)
        let findings = Detectors.findings(system: system, causes: causes, processes: [page])
        return Snapshot(system: system, causes: causes, findings: findings, topProcesses: [page])
    }

    /// Plausible recent history so the sparklines have a shape.
    public static func history(count: Int = 60, end: Date = Date()) -> [(Date, SystemStats)] {
        (0..<count).map { index in
            let date = end.addingTimeInterval(Double(index - count) * 3)
            var stats = snapshot(at: date).system
            let ramp = Double(index) / Double(count)
            let wobble = sin(Double(index) / 4) * 0.08
            stats.usedMemory = UInt64(Double(stats.physicalMemory) * min(0.99, 0.7 + ramp * 0.28 + wobble / 4))
            stats.swapInPerSec *= max(0.05, ramp + wobble)
            stats.swapOutPerSec *= max(0.05, ramp + wobble)
            stats.cpuUser = 0.25 + ramp * 0.12 + wobble / 2
            stats.cpuSystem = 0.1 + ramp * 0.5
            stats.diskReadPerSec *= max(0.05, ramp + wobble)
            stats.diskWritePerSec *= max(0.05, ramp - wobble)
            return (date, stats)
        }
    }
}

extension Demo {
    public static let diagnosis = Diagnosis(
        headline: "Three agent builds plus an index build are filling RAM and swapping",
        explanation: "Four Swift builds for my-app use 17 GB together on a 24 GB Mac, so macOS compresses memory and swaps "
            + "400 MB/s to disk, with 60% of the CPU spent moving pages. Pausing two builds frees enough memory for the "
            + "others to finish. Mail has a separate problem: one page has been spinning for two days.",
        actions: [
            DiagnosisAction(kind: "pause", causeID: "build:300", pid: 0, label: "Pause fix/login-redirect",
                            why: "Youngest full build; resume it after the others finish."),
            DiagnosisAction(kind: "pause", causeID: "build:400", pid: 0, label: "Pause indexing",
                            why: "Index builds can wait."),
            DiagnosisAction(kind: "killProcess", causeID: "app:/System/Applications/Mail.app", pid: 901,
                            label: "Kill stuck Mail page", why: "It has used 34 hours of CPU."),
        ],
        prevention: [
            "Let Headroom's build gate allow 2 builds at a time.",
            "Remove .build folders in finished worktrees (about 60 GB).",
        ],
        generatedAt: Date().addingTimeInterval(-40),
        backend: "demo"
    )
}

extension AppModel {
    /// Loads the demo snapshot instead of measuring the real machine.
    public func loadDemo() {
        for (_, stats) in Demo.history() {
            var snapshot = Demo.snapshot(at: stats.timestamp)
            snapshot.system = stats
            apply(snapshot)
        }
        apply(Demo.snapshot())
        setDiagnosis(Demo.diagnosis)
        setDemoGate()
    }
}
