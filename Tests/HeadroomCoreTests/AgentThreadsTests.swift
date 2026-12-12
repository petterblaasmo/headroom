import Foundation
import Testing
@testable import HeadroomCore

/// Answers `t3` the way T3 Code does, from a list of threads and where each one works.
private func t3(_ threads: [(id: String, status: String, background: Int, worktree: String?)],
                more: [String: [String: Any]] = [:]) -> AgentThreads.Run {
    let list = threads.map { thread -> [String: Any] in
        ["threadId": thread.id, "status": thread.status, "pendingBackgroundTasks": Array(repeating: ["id": "b"], count: thread.background)]
            .merging(more[thread.id] ?? [:]) { _, new in new }
    }
    let places = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0.worktree) })
    let listed = String(decoding: try! JSONSerialization.data(withJSONObject: list), as: UTF8.self)
    return { arguments in
        if arguments.starts(with: ["thread", "list"]) { return listed }
        guard arguments.starts(with: ["thread", "show"]), let place = places[arguments[2]] else { return nil }
        let thread: [String: Any] = ["threadId": arguments[2], "worktreePath": place ?? NSNull()]
        return String(decoding: try! JSONSerialization.data(withJSONObject: ["thread": thread]), as: UTF8.self)
    }
}

@Suite struct AgentThreadsTests {
    @Test func aRunningThreadInTheCheckoutIsWorking() {
        let threads = AgentThreads(run: t3([("a", "running", 0, "/w/shop/fix"), ("b", "completed", 0, "/w/shop/feat")]))
        #expect(threads.ask("/w/shop/fix") == .working)
        #expect(threads.ask("/w/shop/feat") == .open)
    }

    @Test func aFinishedThreadStillWaitingOnBackgroundWorkIsWorking() {
        let threads = AgentThreads(run: t3([("a", "completed", 1, "/w/shop/fix")]))
        #expect(threads.ask("/w/shop/fix") == .working)
    }

    @Test func aThreadWithoutAWorktreeWorksInTheMainCheckout() {
        let run = t3([("a", "running", 0, nil)])
        #expect(AgentThreads(run: run, isMainCheckout: { _ in true }).ask("/w/shop") == .working)
        #expect(AgentThreads(run: run, isMainCheckout: { _ in false }).ask("/w/shop/fix") == .unknown)
    }

    @Test func settledThreadsSayTheirWorkIsDoneUnlessSnoozedOrLongAgo() {
        let recent = ISO8601DateFormatter.string(from: Date().addingTimeInterval(-3_600), timeZone: .gmt,
                                                 formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        let old = ISO8601DateFormatter.string(from: Date().addingTimeInterval(-10 * 86_400), timeZone: .gmt,
                                              formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        let run = t3([("a", "completed", 0, "/w/done"), ("b", "completed", 0, "/w/later"), ("c", "completed", 0, "/w/old")],
                     more: ["a": ["settled": true, "updatedAt": recent],
                            "b": ["settled": true, "snoozed": true, "updatedAt": recent],
                            "c": ["settled": true, "updatedAt": old]])
        let threads = AgentThreads(run: run)
        #expect(threads.ask("/w/done") == .settled)
        #expect(threads.ask("/w/later") == .open)
        #expect(threads.ask("/w/old") == .unknown)
    }

    @Test func withoutT3NothingIsWorking() {
        #expect(AgentThreads(run: { _ in nil }).ask("/w/shop") == .unknown)
        #expect(AgentThreads(run: { _ in "not json" }).ask("/w/shop") == .unknown)
    }

    @Test func answersArriveInTheBackgroundAndAreKeptWhileFresh() async throws {
        let calls = Counter()
        let answer = t3([("a", "running", 0, "/w/shop")])
        let threads = AgentThreads(fresh: 60) { arguments in
            if arguments.starts(with: ["thread", "list"]) { calls.add() }
            return answer(arguments)
        }
        #expect(threads.working(["/w/shop"]).isEmpty)
        for _ in 0..<100 where threads.working(["/w/shop"]).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(threads.working(["/w/shop"]) == ["/w/shop"])
        #expect(calls.value == 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
