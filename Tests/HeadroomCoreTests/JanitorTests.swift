import Foundation
import Testing
@testable import HeadroomCore

@Suite struct JanitorRuleTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let gb: UInt64 = 1_073_741_824

    func facts(worktree: Bool = true, idleDays: Double = 5, live: Bool = false, dirty: Bool = false,
               extras: [String] = [], pr: String? = nil, merged: Bool = false, outputGB: UInt64 = 2) -> CheckoutFacts {
        let root = worktree ? "/Users/you/.t3/worktrees/app/t3-1" : "/Users/you/Developer/app"
        let checkout = Janitor.Checkout(root: root, repo: "/Users/you/Developer/app", isWorktree: worktree,
                                        branch: "feat/search", locked: false)
        let output = CheckoutFacts.Output(path: "\(root)/.build",
                                          size: DiskUsage.Size(allocated: outputGB * gb, reclaimable: outputGB * gb))
        var facts = CheckoutFacts(
            checkout: checkout, project: "app", live: live, lastActivity: now.addingTimeInterval(-idleDays * 86_400),
            dirty: dirty, extras: extras, buildOutput: [output],
            pullRequest: pr.map { PullRequest(number: 7, state: $0, headRefName: "feat/search", url: "") },
            mergedIntoDefault: merged)
        if worktree, !live, !dirty, idleDays >= 3, facts.savedReason != nil {
            facts.worktreeSize = DiskUsage.Size(allocated: (outputGB + 1) * gb, reclaimable: (outputGB + 1) * gb)
        }
        return facts
    }

    @Test func mergedIdleWorktreeIsRemovedWhole() throws {
        let item = try #require(Janitor.item(for: facts(pr: "MERGED"), now: now))
        #expect(item.kind == .worktree)
        #expect(item.safety == .safe)
        #expect(item.bytes == 3 * gb)
        #expect(item.steps == [.removeWorktree(repo: "/Users/you/Developer/app", path: "/Users/you/.t3/worktrees/app/t3-1")])
        #expect(item.reason.contains("PR #7 merged"))
    }

    @Test func ignoredFilesMakeRemovalACheck() throws {
        let item = try #require(Janitor.item(for: facts(extras: [".env.local"], merged: true), now: now))
        #expect(item.kind == .worktree)
        #expect(item.safety == .check)
        #expect(item.reason.contains(".env.local"))
    }

    @Test func openPullRequestKeepsTheWorktreeButNotItsBuildOutput() throws {
        let item = try #require(Janitor.item(for: facts(pr: "OPEN"), now: now))
        #expect(item.kind == .buildOutput)
        #expect(item.safety == .safe)
        #expect(item.bytes == 2 * gb)
        #expect(item.reason.contains("PR #7 is still open"))
        #expect(item.steps == [.deleteBuildOutput(checkout: "/Users/you/.t3/worktrees/app/t3-1",
                                                  path: "/Users/you/.t3/worktrees/app/t3-1/.build")])
    }

    @Test func uncommittedChangesNeverRemoveTheWorktree() throws {
        let item = try #require(Janitor.item(for: facts(dirty: true, pr: "MERGED"), now: now))
        #expect(item.kind == .buildOutput)
        #expect(item.reason.contains("uncommitted"))
    }

    @Test func recentOrRunningCheckoutsAreKept() throws {
        #expect(try #require(Janitor.item(for: facts(live: true, pr: "MERGED"), now: now)).safety == .keep)
        #expect(try #require(Janitor.item(for: facts(idleDays: 0.2, pr: "MERGED"), now: now)).safety == .keep)
    }

    @Test func mergedButRecentWorktreeOnlyOffersBuildOutput() throws {
        let item = try #require(Janitor.item(for: facts(idleDays: 1.5, pr: "MERGED"), now: now))
        #expect(item.kind == .buildOutput)
        #expect(item.safety == .check)
    }

    @Test func mainCheckoutsOnlyLoseBuildOutputAndWaitLonger() throws {
        let recent = try #require(Janitor.item(for: facts(worktree: false, idleDays: 2, merged: true), now: now))
        #expect(recent.kind == .buildOutput)
        #expect(recent.safety == .check)
        let idle = try #require(Janitor.item(for: facts(worktree: false, idleDays: 4, merged: true), now: now))
        #expect(idle.safety == .safe)
        #expect(idle.reason.hasPrefix("Main checkout"))
    }

    @Test func tinyBuildOutputIsNotListed() {
        #expect(Janitor.item(for: facts(pr: "OPEN", outputGB: 0), now: now) == nil)
    }

    @Test func parsesWorktreeList() {
        let output = """
        worktree /repo
        HEAD 1111
        branch refs/heads/main

        worktree /wt/a
        HEAD 2222
        branch refs/heads/feat/a
        locked agent is working

        worktree /wt/gone
        HEAD 3333
        detached
        prunable gitdir file points to non-existent location

        """
        let checkouts = Janitor.parseWorktreeList(output, repo: "/repo")
        // /repo and /wt/a don't exist here, so nothing survives the existence check…
        #expect(checkouts.isEmpty)
        let temporary = FileManager.default.temporaryDirectory.path
        let real = Janitor.parseWorktreeList("worktree \(temporary)\nHEAD 1\nbranch refs/heads/x\nlocked\n", repo: "/repo")
        #expect(real.count == 1)
        #expect(real.first?.branch == "x")
        #expect(real.first?.locked == true)
        #expect(real.first?.isWorktree == true)
    }

    @Test func namesAndFilters() {
        #expect(Janitor.runtimeName("com.apple.CoreSimulator.SimRuntime.iOS-26-1") == "iOS 26.1")
        #expect(Janitor.isDisposable(".DS_Store"))
        #expect(Janitor.isDisposable(".claude/settings.local.json"))
        #expect(Janitor.isDisposable("debug.log"))
        #expect(Janitor.isDisposable("Tests/__pycache__/"))
        #expect(Janitor.isBuildOutputName("DerivedData-iOS"))
        #expect(!Janitor.isBuildOutputName("Sources"))
        #expect(!Janitor.isDisposable(".env.local"))
        #expect(!Janitor.isDisposable("ios/"))
        #expect(Janitor.ago(9 * 86_400) == "9 days ago")
        #expect(Janitor.ago(30 * 86_400) == "4 weeks ago")
    }

    @Test func onlyKnownCachesMayBeDeleted() {
        let home = "/Users/you"
        #expect(Janitor.isAllowedCache("/Users/you/Library/Caches/org.swift.swiftpm", home: home))
        #expect(Janitor.isAllowedCache("/Users/you/Library/Developer/Xcode/DerivedData/App-abc", home: home))
        #expect(Janitor.isAllowedCache("/Users/you/Library/Caches/t3code-updater", home: home))
        #expect(!Janitor.isAllowedCache("/Users/you/Library/Developer/Xcode/DerivedData", home: home))
        #expect(!Janitor.isAllowedCache("/Users/you/Documents", home: home))
        #expect(!Janitor.isAllowedCache("/Users/you/Library/Developer/Xcode/DerivedData/../../../Documents", home: home))
        #expect(!Janitor.isAllowedCache("/Users/you/Library/Caches/com.apple.Safari", home: home))
    }
}

/// Runs real git in a temporary folder.
@Suite(.serialized) struct JanitorGitTests {
    let root: String
    let repo: String

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-janitor-\(UUID().uuidString)").path
        repo = "\(root)/app"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"])
        try ".build/\nbuild/\n.env.local\n".write(toFile: "\(repo)/.gitignore", atomically: true, encoding: .utf8)
        try "hello".write(toFile: "\(repo)/README.md", atomically: true, encoding: .utf8)
        try git(["add", "."])
        try git(["-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-qm", "init"])
    }

    @discardableResult
    func git(_ arguments: [String], in directory: String? = nil) throws -> String {
        let result = Subprocess.run(Subprocess.locate("git") ?? "/usr/bin/git", arguments, in: directory ?? repo)
        guard result.succeeded else { throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: result.error]) }
        return result.output
    }

    func cleanup() { try? FileManager.default.removeItem(atPath: root) }

    @Test func deletesIgnoredBuildOutputButNotTrackedFolders() throws {
        defer { cleanup() }
        let live = LiveFolders(folders: [], programs: [])
        try FileManager.default.createDirectory(atPath: "\(repo)/.build/debug", withIntermediateDirectories: true)
        try "x".write(toFile: "\(repo)/.build/debug/app", atomically: true, encoding: .utf8)
        #expect(Janitor.perform(.deleteBuildOutput(checkout: repo, path: "\(repo)/.build"), home: root, live: live) == nil)
        #expect(!FileManager.default.fileExists(atPath: "\(repo)/.build"))

        // A `build` folder with a tracked file stays, even though .gitignore lists it
        // (git then stops calling the folder ignored, which is the first check to refuse).
        try FileManager.default.createDirectory(atPath: "\(repo)/build", withIntermediateDirectories: true)
        try "keep".write(toFile: "\(repo)/build/script.sh", atomically: true, encoding: .utf8)
        try git(["add", "-f", "build/script.sh"])
        let refusal = Janitor.perform(.deleteBuildOutput(checkout: repo, path: "\(repo)/build"), home: root, live: live)
        #expect(refusal != nil)
        #expect(FileManager.default.fileExists(atPath: "\(repo)/build/script.sh"))

        // Not a build folder name, and outside the checkout.
        #expect(Janitor.perform(.deleteBuildOutput(checkout: repo, path: "\(repo)/README.md"), home: root, live: live) != nil)
        #expect(Janitor.perform(.deleteBuildOutput(checkout: repo, path: "\(root)/.build"), home: root, live: live) != nil)
        // In use.
        let busy = LiveFolders(folders: ["\(repo)/Sources"], programs: [])
        try FileManager.default.createDirectory(atPath: "\(repo)/.build", withIntermediateDirectories: true)
        #expect(Janitor.perform(.deleteBuildOutput(checkout: repo, path: "\(repo)/.build"), home: root, live: busy) != nil)
    }

    @Test func removesCleanWorktreesAndGitRefusesDirtyOnes() throws {
        defer { cleanup() }
        let live = LiveFolders(folders: [], programs: [])
        let clean = "\(root)/wt-clean"
        let dirty = "\(root)/wt-dirty"
        try git(["worktree", "add", "-q", "-b", "feat/clean", clean])
        try git(["worktree", "add", "-q", "-b", "feat/dirty", dirty])
        try FileManager.default.createDirectory(atPath: "\(clean)/.build", withIntermediateDirectories: true)
        try "new".write(toFile: "\(dirty)/notes.txt", atomically: true, encoding: .utf8)

        let checkouts = Janitor.parseWorktreeList(try git(["worktree", "list", "--porcelain"]), repo: repo)
        #expect(checkouts.count == 3)

        let facts = CheckoutFacts.gather(checkouts.first { $0.root.hasSuffix("wt-dirty") }!,
                                         repo: RepoFacts(defaultBranch: "main"), live: live, now: Date())
        #expect(facts.dirty)
        #expect(facts.mergedIntoDefault)

        #expect(Janitor.perform(.removeWorktree(repo: repo, path: clean), home: root, live: live) == nil)
        #expect(!FileManager.default.fileExists(atPath: clean))
        #expect(try git(["branch", "--list", "feat/clean"]).contains("feat/clean"))

        let refusal = Janitor.perform(.removeWorktree(repo: repo, path: dirty), home: root, live: live)
        #expect(refusal != nil)
        #expect(FileManager.default.fileExists(atPath: "\(dirty)/notes.txt"))
    }
}

@Suite struct CleanupAdviceTests {
    @Test func picksAreValidatedAndPathsStayLocal() {
        let item = { (id: String, safety: CleanupSafety) in
            CleanupItem(id: id, kind: .buildOutput, title: "app · \(id)", detail: "", path: "/Users/you/secret/\(id)",
                        bytes: 1_073_741_824, safety: safety, reason: "", lastUsed: nil, steps: [])
        }
        let report = DiskReport(scannedAt: Date(), duration: 1, freeBytes: 10, totalBytes: 100, checkouts: 3,
                                items: [item("a", .safe), item("b", .check), item("c", .keep)])
        let message = CleanupPrompt.userMessage(report: report)
        #expect(!message.text.contains("/Users/you"))
        #expect(message.refs.count == 2)
        #expect(!message.refs.values.contains("c"))

        let advice = CleanupAdvice(headline: "", explanation: "", picks: [
            .init(id: "a", why: ""), .init(id: "a", why: ""), .init(id: "c", why: ""), .init(id: "zzz", why: ""),
            .init(id: "b", why: ""),
        ], cautions: [])
        #expect(advice.validated(against: report).map(\.id) == ["a", "b"])
    }
}
