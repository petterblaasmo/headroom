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

    /// Moves processes to background priority: the efficient end of the processor, at a low clock. What they
    /// start from then on is slowed with them.
    @discardableResult
    public static func slow(_ pids: [Int32]) -> [Int32] {
        pids.filter { setpriority(PRIO_DARWIN_PROCESS, id_t($0), PRIO_DARWIN_BG) != 0 }
    }

    /// Undoes `slow`. Does nothing to a process that was not slowed.
    @discardableResult
    public static func fullSpeed(_ pids: [Int32]) -> [Int32] {
        pids.filter { setpriority(PRIO_DARWIN_PROCESS, id_t($0), 0) != 0 }
    }

    /// Full speed for every process of this user, whoever slowed it: a slowed process passes it on to what it
    /// starts, which no list of ours knows. Nothing changes for one that was never slowed, or that slowed itself.
    public static func fullSpeedEverywhere() { fullSpeed(Sys.allPIDs()) }

    /// Whether it waits for something to connect to it.
    public static func listens(_ pid: Int32) -> Bool { !Sys.tcpSockets(pid).listening.isEmpty }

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

public enum TestBrowsers {
    /// How long nothing must have happened in a test browser before it is called unused.
    public static let unusedAfter: TimeInterval = 600
    /// CPU, in percent of one core, that a test browser uses when something is going on in it.
    public static let busyCPU = 1.0
}

public enum Simulators {
    /// How long no app must have done anything in a simulator before it is called unused.
    public static let unusedAfter: TimeInterval = 600
    /// How long an unused simulator is kept while no T3 Code thread is working anywhere.
    public static let unusedWhileNoAgentWorks: TimeInterval = 1_800

    /// How long a simulator must sit unused before the rule shuts it down. Nothing records which thread booted
    /// a simulator, so this goes by the whole Mac: while no T3 Code thread is working anywhere, no agent is
    /// about to run a test in it, and half an hour is enough. `agentsWorking` is nil while T3 Code has not
    /// answered for every agent's checkout, and then the rule's own time holds.
    public static func shutAfter(_ rule: TimeInterval, agentsWorking: Bool?) -> TimeInterval {
        agentsWorking == false ? min(rule, unusedWhileNoAgentWorks) : rule
    }
    /// CPU, in percent of one core, that the apps open in a simulator use together when someone is using them.
    public static let busyCPU = 1.0

    /// Shuts a booted simulator down, as Simulator's own menu does: what is installed in it stays. False if
    /// `simctl` refused.
    @discardableResult
    public static func shutDown(_ id: String) -> Bool {
        Subprocess.run("/usr/bin/xcrun", ["simctl", "shutdown", id], timeout: 60).succeeded
    }
}
