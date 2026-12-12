import Foundation
import Testing
@testable import HeadroomCore

private let gb: UInt64 = 1_073_741_824

/// Feeds a `Relief` one sample every three seconds, the way the app does.
private struct Run {
    var relief = Relief()
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    /// `builds` are (pid, GB) pairs; each is a build in a checkout of its own.
    mutating func pass(_ seconds: TimeInterval, _ pressure: MemoryPressure, builds: [(Int32, Double)],
                       handsOff: Set<String> = [], working: Set<String> = []) -> [Relief.Step] {
        var steps: [Relief.Step] = []
        for _ in 0..<Int(seconds / 3) {
            now.addTimeInterval(3)
            let causes = builds.map { build($0.0, memory: UInt64($0.1 * Double(gb))) }
            let snapshot = Snapshot(system: stats(pressure: pressure), causes: causes, findings: [], topProcesses: [])
            steps += relief.step(snapshot, handsOff: handsOff, working: working, now: now)
        }
        return steps
    }
}

private func paused(_ steps: [Relief.Step]) -> [String] {
    steps.compactMap { step -> String? in
        if case .pause(let hold) = step { return hold.id }
        return nil
    }
}

private func resumed(_ steps: [Relief.Step]) -> [String] {
    steps.compactMap { step -> String? in
        if case .resume(let hold, _) = step { return hold.id }
        return nil
    }
}

private let three: [(Int32, Double)] = [(1, 5), (2, 4), (3, 3)]

@Suite struct ReliefTests {
    @Test func nothingHappensWhileMemoryKeepsUp() {
        var run = Run()
        #expect(run.pass(300, .normal, builds: three).isEmpty)
    }

    @Test func aShortSpikePassesWithoutAPause() {
        var run = Run()
        #expect(run.pass(12, .warning, builds: three).isEmpty)
        #expect(run.pass(120, .normal, builds: three).isEmpty)
    }

    @Test func sustainedStrainPausesTheHeaviestThenOneMoreAndKeepsOneRunning() throws {
        var run = Run()
        #expect(run.pass(15, .warning, builds: three).isEmpty)
        let first = run.pass(3, .warning, builds: three)
        guard case .pause(let hold) = try #require(first.first) else {
            Issue.record("expected a pause")
            return
        }
        #expect(hold.id == "work:build:1")
        #expect(hold.pids == [1])
        #expect(hold.bytes == 5 * gb)
        #expect(hold.parts == "build")
        // It waits to see what that did before freezing another.
        #expect(run.pass(18, .warning, builds: three).isEmpty)
        #expect(paused(run.pass(3, .warning, builds: three)) == ["work:build:2"])
        // The last one running is never frozen: there would be nobody left to make room for.
        #expect(run.pass(120, .warning, builds: three).isEmpty)
        #expect(run.relief.holds.map(\.id) == ["work:build:1", "work:build:2"])
    }

    @Test func aBuildAloneIsLeftAlone() {
        var run = Run()
        #expect(run.pass(120, .critical, builds: [(1, 9)]).isEmpty)
    }

    @Test func smallWorkIsNotWorthFreezing() {
        var run = Run()
        #expect(run.pass(120, .warning, builds: [(1, 0.5), (2, 0.4)]).isEmpty)
    }

    @Test func calmLetsThemGoOneAtATimeLatestFirst() {
        var run = Run()
        _ = run.pass(60, .warning, builds: three)
        #expect(run.relief.holds.count == 2)
        #expect(run.pass(27, .normal, builds: three).isEmpty)
        let first = run.pass(3, .normal, builds: three)
        #expect(first == [.resume(run.hold("work:build:2", from: first), .room)])
        #expect(run.pass(27, .normal, builds: three).isEmpty)
        #expect(resumed(run.pass(3, .normal, builds: three)) == ["work:build:1"])
        #expect(run.relief.holds.isEmpty)
    }

    @Test func nothingStaysFrozenPastTheLimitAndTheNextOneTakesItsTurn() {
        var run = Run()
        let two: [(Int32, Double)] = [(1, 5), (2, 4)]
        #expect(paused(run.pass(18, .warning, builds: two)) == ["work:build:1"])
        #expect(run.pass(297, .warning, builds: two).isEmpty)
        let steps = run.pass(3, .warning, builds: two)
        #expect(resumed(steps) == ["work:build:1"])
        if case .resume(_, let why) = steps[0] { #expect(why == .tooLong) }
        // Memory is still short, so the other build waits now and the first gets somewhere.
        #expect(paused(steps) == ["work:build:2"])
        #expect(paused(run.pass(120, .warning, builds: two)).isEmpty)
    }

    @Test func whatAPersonResumesIsSpared() {
        var run = Run()
        _ = run.pass(18, .warning, builds: three)
        run.relief.letGo("work:build:1", now: run.now)
        #expect(run.relief.holds.isEmpty)
        // The next pause goes to the next heaviest, not back to the one just resumed by hand.
        #expect(paused(run.pass(30, .warning, builds: three)) == ["work:build:2"])
    }

    @Test func strainRightAfterLettingGoDoublesTheCalmNeeded() {
        var run = Run()
        let two: [(Int32, Double)] = [(1, 5), (2, 4)]
        _ = run.pass(18, .warning, builds: two)
        #expect(resumed(run.pass(30, .normal, builds: two)) == ["work:build:1"])
        #expect(run.relief.calmNeeded == 30)
        #expect(paused(run.pass(30, .warning, builds: two)) == ["work:build:1"])
        #expect(run.relief.calmNeeded == 60)
        #expect(run.pass(54, .normal, builds: two).isEmpty)
        #expect(resumed(run.pass(6, .normal, builds: two)) == ["work:build:1"])
    }

    @Test func whatAPersonPausedIsTheirs() {
        var run = Run()
        // With the heaviest already paused by hand, one of the other two can still wait.
        #expect(paused(run.pass(18, .warning, builds: three, handsOff: ["work:build:1"])) == ["work:build:2"])
        var other = Run()
        #expect(other.pass(120, .warning, builds: [(1, 5), (2, 4)], handsOff: ["work:build:1"]).isEmpty)
    }

    @Test func workNoAgentIsWaitingOnGoesFirst() throws {
        var run = Run()
        let steps = run.pass(18, .warning, builds: three, working: ["work:build:1"])
        #expect(paused(steps) == ["work:build:2"])
        #expect(try #require(run.relief.holds.first).agentWorking == false)
    }

    @Test func aWorkingAgentsBuildWaitsWhenNothingIdleIsBigEnough() throws {
        var run = Run()
        let builds: [(Int32, Double)] = [(1, 5), (2, 4), (3, 0.5)]
        #expect(paused(run.pass(18, .warning, builds: builds, working: ["work:build:1", "work:build:2"])) == ["work:build:1"])
        #expect(try #require(run.relief.holds.first).agentWorking)
    }

    @Test func workThatEndedWhileFrozenIsForgotten() {
        var run = Run()
        _ = run.pass(18, .warning, builds: three)
        let steps = run.pass(3, .warning, builds: [(2, 4), (3, 3)])
        #expect(resumed(steps) == ["work:build:1"])
        if case .resume(_, let why) = steps[0] { #expect(why == .gone) }
        #expect(run.relief.holds.isEmpty)
    }

    @Test func swappingHardCountsAsStrainBeforeMacOSSaysSo() {
        #expect(!Relief.strained(stats()))
        #expect(Relief.strained(stats(pressure: .warning)))
        #expect(Relief.strained(stats(swapRate: 40 * 1_048_576)))
    }

    @Test func holdsSayWhatWaits() {
        let now = Date()
        let one = Relief.Hold(id: "a", title: "shop", parts: "build", pids: [], bytes: 5 * gb, since: now)
        #expect(one.sentence == "The build in shop held 5.0 GB. It carries on when there is room.")
        let more = Relief.Hold(id: "a", title: "shop", parts: "build, 4 test browsers", pids: [], bytes: 6 * gb, since: now)
        #expect(more.sentence == "The build and 4 test browsers in shop held 6.0 GB. They carry on when there is room.")
    }

    @Test func theLedgerLetsGoWhatACrashLeftFrozen() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var resumed: [Int32] = []
        #expect(PausedLedger.recover(from: file) { resumed += $0 }.isEmpty)
        PausedLedger.write([30, 10, 20], to: file)
        #expect(PausedLedger.recover(from: file) { resumed += $0 } == [10, 20, 30])
        #expect(resumed == [10, 20, 30])
        // Once is enough.
        #expect(PausedLedger.recover(from: file) { resumed += $0 }.isEmpty)
        PausedLedger.write([7], to: file)
        PausedLedger.write([], to: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func eventsAreKeptInOrderAndPruned() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let history = try #require(History(file: file))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pause = HistoryEvent(at: now.addingTimeInterval(-600), kind: .pause, subject: "shop · main", seconds: 95, bytes: 5 * gb)
        let freed = HistoryEvent(at: now.addingTimeInterval(-60), kind: .freed, subject: "3 worktrees", bytes: 21 * gb)
        history.record(freed)
        history.record(pause)
        history.record(HistoryEvent(at: now.addingTimeInterval(-40 * 86_400), kind: .hold, subject: "old", seconds: 30))
        #expect(history.events(since: now.addingTimeInterval(-3_600)) == [pause, freed])
        // The day's tally counts each kind.
        history.record(HistoryEvent(at: now.addingTimeInterval(-30), kind: .hold, subject: "shop", seconds: 40))
        history.record(HistoryEvent(at: now.addingTimeInterval(-20), kind: .hold, subject: "shop", seconds: 20))
        let tally = history.day(since: now.addingTimeInterval(-3_600), now: now).tally
        #expect(tally == DayTally(buildsHeld: 2, heldSeconds: 60, pauses: 1, pausedSeconds: 95, freedBytes: 21 * gb))
        #expect(!tally.isEmpty)
        #expect(DayTally([]).isEmpty)
        history.prune(now: now)
        #expect(history.events(since: .distantPast).count == 4)
    }
}

extension Run {
    /// The hold a step let go, to compare whole steps.
    fileprivate func hold(_ id: String, from steps: [Relief.Step]) -> Relief.Hold {
        for step in steps {
            if case .resume(let hold, _) = step, hold.id == id { return hold }
        }
        return Relief.Hold(id: "", title: "", parts: "", pids: [], bytes: 0, since: now)
    }
}

@Test func anEventSaysWhatWasDoneAndWhy() throws {
    let at = Date(timeIntervalSince1970: 1_800_000_000)
    let gb: UInt64 = 1_073_741_824
    let hold = HistoryEvent(at: at, kind: .hold, subject: "shop · main", seconds: 480, note: "2 of 2 build slots are in use")
    #expect(hold.who == "shop · main")
    #expect(hold.what == "Build waited 8 min · 2 of 2 build slots are in use")
    #expect(HistoryEvent(at: at, kind: .pause, subject: "shop", seconds: 180, bytes: 5 * gb, note: "memory was short").what
        == "Paused for 3 min, held 5.0 GB · memory was short")
    let freed = HistoryEvent(at: at, kind: .freed, subject: "2 finished worktrees", bytes: 21 * gb)
    #expect(freed.who == "Disk")
    #expect(freed.what == "Freed 21 GB · 2 finished worktrees")
    // Events from before notes were kept have none.
    #expect(HistoryEvent(at: at, kind: .hold, subject: "shop", seconds: 40).what == "Build waited 40 s")
    let updated = HistoryEvent(at: at, kind: .updated, subject: "0.3.0", note: "was 0.2.0")
    #expect(updated.who == "Headroom")
    #expect(updated.what == "Updated to 0.3.0 · was 0.2.0")
    // The note is kept with the event.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = try #require(History(file: file))
    history.record(hold)
    #expect(history.events(since: at.addingTimeInterval(-1)) == [hold])
}
