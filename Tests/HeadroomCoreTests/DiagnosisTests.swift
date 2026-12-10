import Foundation
import Testing
@testable import HeadroomCore

private let gb: UInt64 = 1_073_741_824

private func snapshot() -> Snapshot {
    let host = Cause(id: "app:/Applications/T3 Code.app", kind: .app, title: "T3 Code", detail: "", anchorPID: 10, pids: [10, 11],
                     repo: nil, agentName: nil, appPath: "/Applications/T3 Code.app", footprint: 6 * gb, cpuPercent: 20, diskWritePerSec: 0)
    let mail = Cause(id: "app:/Applications/Mail.app", kind: .app, title: "Mail", detail: "", anchorPID: 30, pids: [30, 31],
                     repo: nil, agentName: nil, appPath: "/Applications/Mail.app", footprint: gb, cpuPercent: 150, diskWritePerSec: 0)
    let build = Cause(id: "build:40", kind: .build, title: "Swift build", detail: "", anchorPID: 40, pids: [40, 41],
                      repo: RepoInfo(root: "/w", project: "app", branch: "feat/x", isWorktree: true), agentName: "claude",
                      appPath: nil, footprint: 4 * gb, cpuPercent: 400, diskWritePerSec: 0)
    let kernel = Cause(id: "proc:WindowServer", kind: .system, title: "WindowServer", detail: "", anchorPID: 168, pids: [168],
                       repo: nil, agentName: nil, appPath: nil, footprint: gb, cpuPercent: 20, diskWritePerSec: 0)
    return Snapshot(system: stats(pressure: .critical), causes: [host, mail, build, kernel], findings: [], topProcesses: [],
                    agentHostIDs: [host.id])
}

private func action(_ kind: String, _ causeID: String, pid: Int = 0) -> DiagnosisAction {
    DiagnosisAction(kind: kind, causeID: causeID, pid: pid, label: "\(kind) \(causeID)", why: "")
}

@Test func keepsSafeActionsThatPointAtRealCauses() {
    let diagnosis = Diagnosis(headline: "", explanation: "", actions: [
        action("pause", "build:40"),
        action("quitApp", "app:/Applications/Mail.app"),
        action("killProcess", "app:/Applications/Mail.app", pid: 31),
        action("revealInFinder", "build:40"),
    ], prevention: [])
    let kinds = diagnosis.validated(against: snapshot()).map(\.kind)
    #expect(kinds == [.pause, .quitApp, .killProcess, .revealInFinder])
}

@Test func dropsActionsThatWouldHurt() {
    let diagnosis = Diagnosis(headline: "", explanation: "", actions: [
        action("quitApp", "app:/Applications/T3 Code.app"),      // hosts the agents
        action("terminate", "app:/Applications/T3 Code.app"),
        action("pause", "proc:WindowServer"),                     // system process
        action("killProcess", "app:/Applications/Mail.app", pid: 999), // pid not in that cause
        action("quitApp", "build:40"),                            // not an app
        action("pause", "build:does-not-exist"),
        action("reboot", "build:40"),                             // unknown kind
    ], prevention: [])
    #expect(diagnosis.validated(against: snapshot()).isEmpty)
}

@Test func targetsAreTheCausesItActsOn() {
    let diagnosis = Diagnosis(headline: "", explanation: "", actions: [
        action("quitApp", "app:/Applications/Mail.app"),
        action("pause", "build:40"),
        action("pause", "build:does-not-exist"),
    ], prevention: [])
    let before = snapshot()
    let targets = diagnosis.targets(in: before)
    #expect(targets == ["app:/Applications/Mail.app", "build:40"])
    var after = before
    after.causes.removeAll { $0.id == "app:/Applications/Mail.app" }
    #expect(!targets.allSatisfy { after.cause($0) != nil })
}

@Test func schemaIsValidJSON() throws {
    let object = try JSONSerialization.jsonObject(with: Data(Diagnosis.schema.utf8)) as? [String: Any]
    #expect(object?["type"] as? String == "object")
    let properties = try #require(object?["properties"] as? [String: Any])
    #expect(Set(properties.keys) == ["headline", "explanation", "actions", "prevention"])
}

@Test func promptCarriesCauseIDsAndHosts() throws {
    let message = DiagnosisPrompt.userMessage(snapshot: snapshot(), trend: nil, paused: ["build:40"])
    let json = try #require(message.split(separator: "\n", maxSplits: 1).last)
    let payload = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let causes = try #require(payload["causes"] as? [[String: Any]])
    #expect(causes.map { $0["id"] as? String } == ["app:/Applications/T3 Code.app", "app:/Applications/Mail.app", "build:40", "proc:WindowServer"])
    #expect(causes.first { $0["id"] as? String == "build:40" }?["paused"] as? Bool == true)
    #expect(payload["agentHostIDs"] as? [String] == ["app:/Applications/T3 Code.app"])
}

@Test func promptCarriesTheDiskScanWithoutPaths() throws {
    let item = CleanupItem(id: "worktree:/Users/you/wt", kind: .worktree, title: "app · feat/x", detail: "", path: "/Users/you/wt",
                           bytes: 5 * 1_073_741_824, safety: .safe, reason: "", lastUsed: nil, steps: [])
    let report = DiskReport(scannedAt: Date(), duration: 1, freeBytes: 0, totalBytes: 0, checkouts: 1, items: [item])
    let message = DiagnosisPrompt.userMessage(snapshot: snapshot(), trend: nil, paused: [], disk: report)
    #expect(message.contains("\"safeGB\":5"))
    #expect(message.contains("app · feat/x: worktree, 5.0 GB"))
    #expect(!message.contains("/Users/you"))
}
