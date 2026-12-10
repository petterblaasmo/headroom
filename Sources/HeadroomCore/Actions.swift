import Darwin
import Foundation

public enum ProcessControl {
    /// SIGSTOP freezes a process tree without losing its work. Frozen processes stop touching memory,
    /// so the kernel can stop thrashing while they wait.
    @discardableResult
    public static func pause(_ pids: [Int32]) -> [Int32] {
        Sys.signal(SIGSTOP, pids: pids)
    }

    @discardableResult
    public static func resume(_ pids: [Int32]) -> [Int32] {
        Sys.signal(SIGCONT, pids: pids)
    }

    /// SIGTERM now, SIGKILL for anything still alive after `grace` seconds.
    public static func terminate(_ pids: [Int32], grace: TimeInterval = 5) async {
        // A stopped process can't handle SIGTERM until it runs again.
        Sys.signal(SIGCONT, pids: pids)
        Sys.signal(SIGTERM, pids: pids)
        try? await Task.sleep(for: .seconds(grace))
        let survivors = pids.filter { kill($0, 0) == 0 }
        Sys.signal(SIGKILL, pids: survivors)
    }

    public static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }
}

public enum Simulators {
    /// How long no app must have done anything in a simulator before it is called unused.
    public static let unusedAfter: TimeInterval = 600
    /// CPU, in percent of one core, that the apps open in a simulator use together when someone is using them.
    public static let busyCPU = 1.0

    /// Shuts a booted simulator down, as Simulator's own menu does: what is installed in it stays. False if
    /// `simctl` refused.
    @discardableResult
    public static func shutDown(_ id: String) -> Bool {
        Subprocess.run("/usr/bin/xcrun", ["simctl", "shutdown", id], timeout: 60).succeeded
    }
}
