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
