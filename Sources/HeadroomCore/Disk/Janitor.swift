import Foundation

// MARK: - Model

public enum CleanupKind: String, Codable, Sendable, CaseIterable {
    /// A finished git worktree, removed with `git worktree remove` (never `--force`).
    case worktree
    /// Git-ignored build folders in a checkout: `.build`, `node_modules`, `.next`…
    case buildOutput
    /// DerivedData and device support files.
    case xcode
    case simulator
    /// Tool caches that fill themselves again.
    case cache
}

public enum CleanupSafety: String, Codable, Sendable, Comparable {
    /// Nothing is lost: it is rebuilt, downloaded again, or already saved in git.
    case safe
    /// Probably fine, but read the reason first.
    case check
    /// In use. Listed so the numbers add up, never removed.
    case keep

    private var rank: Int {
        switch self {
        case .safe: 0
        case .check: 1
        case .keep: 2
        }
    }

    public static func < (lhs: CleanupSafety, rhs: CleanupSafety) -> Bool { lhs.rank < rhs.rank }
}

/// One thing to do when an item is cleaned. Each step is checked again right before it runs.
public enum CleanupStep: Codable, Sendable, Hashable {
    case deleteBuildOutput(checkout: String, path: String)
    case removeWorktree(repo: String, path: String)
    case deleteCache(path: String)
    case simulator(action: String, udid: String)
}

public struct CleanupItem: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var kind: CleanupKind
    public var title: String
    public var detail: String
    public var path: String
    /// What cleaning frees. Clones and hard links shared with other files are not counted.
    public var bytes: UInt64
    public var safety: CleanupSafety
    public var reason: String
    public var lastUsed: Date?
    public var steps: [CleanupStep]

    public init(id: String, kind: CleanupKind, title: String, detail: String, path: String, bytes: UInt64,
                safety: CleanupSafety, reason: String, lastUsed: Date?, steps: [CleanupStep]) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.path = path
        self.bytes = bytes
        self.safety = safety
        self.reason = reason
        self.lastUsed = lastUsed
        self.steps = steps
    }
}

public struct DiskReport: Codable, Sendable {
    public var scannedAt: Date
    public var duration: TimeInterval
    public var freeBytes: UInt64
    public var totalBytes: UInt64
    public var checkouts: Int
    public var items: [CleanupItem]

    public init(scannedAt: Date, duration: TimeInterval, freeBytes: UInt64, totalBytes: UInt64, checkouts: Int,
                items: [CleanupItem]) {
        self.scannedAt = scannedAt
        self.duration = duration
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.checkouts = checkouts
        self.items = items
    }

    public func bytes(_ safety: CleanupSafety) -> UInt64 {
        items.filter { $0.safety == safety }.reduce(0) { $0 + $1.bytes }
    }

    public func items(_ safety: CleanupSafety) -> [CleanupItem] { items.filter { $0.safety == safety } }

    public func item(_ id: String) -> CleanupItem? { items.first { $0.id == id } }

    static var file: URL { HeadroomSettings.directory.appendingPathComponent("disk-report.json") }

    /// The last scan, so the menu opens with numbers instead of a spinner.
    public static func load() -> DiskReport? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder.gate.decode(DiskReport.self, from: data)
    }

    public func save() {
        try? FileManager.default.createDirectory(at: HeadroomSettings.directory, withIntermediateDirectories: true)
        try? JSONEncoder.gate.encode(self).write(to: Self.file, options: .atomic)
    }
}

public struct ScanProgress: Sendable {
    public var done: Int
    public var total: Int
    public var current: String

    public init(done: Int, total: Int, current: String) {
        self.done = done
        self.total = total
        self.current = current
    }
}

// MARK: - Scan

/// Finds disk space that can go: finished agent worktrees, build output in idle checkouts,
/// Xcode leftovers, unused simulators and tool caches. It only reports; `clean` acts, one item at a time.
public enum Janitor {
    /// Folder names that hold generated output. Only deleted when git also says they're ignored and untracked.
    public static let buildOutputNames: Set<String> = [
        ".build", "build", "node_modules", ".next", ".turbo", ".expo", "dist", "target", "DerivedData", "Pods",
        ".svelte-kit", ".nuxt", ".output", ".gradle", ".parcel-cache", ".angular", "coverage",
    ]
    /// Also `DerivedData-iOS` and the like, which scripts pass to `xcodebuild -derivedDataPath`.
    public static func isBuildOutputName(_ name: String) -> Bool {
        buildOutputNames.contains(name) || name.hasPrefix("DerivedData")
    }

    /// Ignored files that don't matter when a finished worktree goes away.
    static let disposableNames: Set<String> = [
        ".DS_Store", ".swiftpm", "xcuserdata", ".idea", ".vscode", ".eslintcache", "next-env.d.ts", "expo-env.d.ts",
        ".cache", "settings.local.json", "__pycache__", ".pytest_cache",
    ]
    static let disposableSuffixes = [".log", ".tsbuildinfo"]

    static let day: TimeInterval = 86_400
    /// Smallest item worth listing.
    static let minimumBytes: UInt64 = 50 * 1_048_576

    public static func scan(settings: HeadroomSettings = .load(), now: Date = Date(),
                            progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) -> DiskReport {
        let started = Date()
        let previousIOPolicy = DiskUsage.throttleIO()
        defer { DiskUsage.restoreIOPolicy(previousIOPolicy) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let live = LiveFolders.current(home: home)
        let checkouts = discoverCheckouts(home: home, roots: settings.scanRoots)
        let repos = Array(Set(checkouts.map(\.repo))).sorted()
        let repoFacts = Locked<[String: RepoFacts]>([:])
        concurrently(repos, workers: 4) { repo in
            let facts = RepoFacts.gather(repo: repo)
            repoFacts.mutate { $0[repo] = facts }
        }
        let total = checkouts.count + 1
        let done = Locked(0)
        let items = Locked<[CleanupItem]>([])
        let repoInfo = repoFacts.value
        let threads = AgentThreads()
        concurrently(checkouts, workers: 4) { checkout in
            let restore = DiskUsage.throttleIO()
            defer { DiskUsage.restoreIOPolicy(restore) }
            let facts = CheckoutFacts.gather(checkout, repo: repoInfo[checkout.repo] ?? RepoFacts(), live: live, now: now,
                                             threads: threads)
            if let item = item(for: facts, now: now) { items.mutate { $0.append(item) } }
            let count = done.mutate { $0 += 1; return $0 }
            progress(ScanProgress(done: count, total: total, current: checkout.root))
        }
        progress(ScanProgress(done: total - 1, total: total, current: "Xcode, simulators and caches"))
        let global = globalItems(home: home, live: live, now: now)
        progress(ScanProgress(done: total, total: total, current: ""))
        let disk = Sys.diskSpace()
        let sorted = (items.value + global).sorted {
            $0.safety != $1.safety ? $0.safety < $1.safety : $0.bytes > $1.bytes
        }
        return DiskReport(scannedAt: now, duration: Date().timeIntervalSince(started), freeBytes: disk.free,
                          totalBytes: disk.total, checkouts: checkouts.count, items: sorted)
    }

    // MARK: Decisions

    /// What to offer for a checkout, from facts alone (no I/O), so the rules can be tested.
    static func item(for facts: CheckoutFacts, now: Date) -> CleanupItem? {
        let checkout = facts.checkout
        let idle = now.timeIntervalSince(facts.lastActivity)
        let outputBytes = facts.buildOutput.reduce(0) { $0 + $1.size.reclaimable }
        let name = checkout.branch ?? (checkout.root as NSString).lastPathComponent
        let title = "\(facts.project) · \(name)"
        let used = "last used \(ago(idle))"
        let deleteOutput = facts.buildOutput.map { CleanupStep.deleteBuildOutput(checkout: checkout.root, path: $0.path) }
        let outputSummary = facts.buildOutput.sorted { $0.size.reclaimable > $1.size.reclaimable }.prefix(3)
            .map { "\(($0.path as NSString).lastPathComponent) \(Format.bytes($0.size.reclaimable))" }
            .joined(separator: ", ")

        func output(_ safety: CleanupSafety, _ reason: String) -> CleanupItem? {
            guard outputBytes >= minimumBytes else { return nil }
            return CleanupItem(id: "output:\(checkout.root)", kind: .buildOutput, title: title,
                               detail: "\(outputSummary) · \(used)", path: checkout.root, bytes: outputBytes,
                               safety: safety, reason: reason, lastUsed: facts.lastActivity, steps: deleteOutput)
        }

        if facts.live { return output(.keep, "A running process is working in this folder.") }
        if idle < day { return output(.keep, "Used in the last day.") }
        // A thread that is not settled yet, snoozed ones included, will come back to its worktree.
        let threadOpen = facts.thread == .working || facts.thread == .open

        if checkout.isWorktree, !checkout.locked, !facts.dirty, !threadOpen, idle >= facts.worktreeAge, let saved = facts.savedReason,
           let bytes = facts.worktreeSize?.reclaimable, bytes >= minimumBytes {
            let extras = facts.extras.prefix(3).joined(separator: ", ")
            let safety: CleanupSafety = facts.extras.isEmpty ? .safe : .check
            let settled = facts.thread == .settled ? " Its T3 Code thread is settled." : ""
            let reason = facts.extras.isEmpty
                ? "\(saved).\(settled) No uncommitted changes; the branch and its commits stay in the repo."
                : "\(saved),\(settled.isEmpty ? "" : " its T3 Code thread is settled,") but removing it also deletes ignored files: \(extras)."
            return CleanupItem(id: "worktree:\(checkout.root)", kind: .worktree, title: title,
                               detail: "\(saved) · \(used)", path: checkout.root, bytes: bytes, safety: safety,
                               reason: reason, lastUsed: facts.lastActivity,
                               steps: [.removeWorktree(repo: checkout.repo, path: checkout.root)])
        }

        let threshold = checkout.isWorktree ? 2 * day : 3 * day
        let safety: CleanupSafety = idle >= threshold ? .safe : .check
        let rebuild = "Build output only; the next build recreates it."
        let reason: String
        if !checkout.isWorktree {
            reason = "Main checkout. \(rebuild)"
        } else if facts.dirty {
            reason = "Has uncommitted changes, so the worktree stays. \(rebuild)"
        } else if threadOpen {
            reason = "Its T3 Code thread is not settled yet, so the worktree stays. \(rebuild)"
        } else if let pr = facts.pullRequest, pr.state == "OPEN" {
            reason = "PR #\(pr.number) is still open, so the worktree stays. \(rebuild)"
        } else if facts.savedReason == nil {
            reason = "Not merged yet, so the worktree stays. \(rebuild)"
        } else {
            reason = rebuild
        }
        return output(safety, reason)
    }

    static func ago(_ seconds: TimeInterval) -> String {
        let days = Int(seconds / day)
        if days >= 14 { return "\(days / 7) weeks ago" }
        if days >= 2 { return "\(days) days ago" }
        if days == 1 { return "yesterday" }
        let hours = Int(seconds / 3_600)
        return hours >= 1 ? "\(hours) h ago" : "just now"
    }

    static func isDisposable(_ ignored: String) -> Bool {
        let name = (ignored.hasSuffix("/") ? String(ignored.dropLast()) : ignored).split(separator: "/").last.map(String.init) ?? ignored
        return disposableNames.contains(name) || disposableSuffixes.contains { name.hasSuffix($0) }
    }

    // MARK: Discovery

    struct Checkout: Sendable, Hashable {
        var root: String
        /// The main checkout this one belongs to (itself, if it is the main checkout).
        var repo: String
        var isWorktree: Bool
        var branch: String?
        var locked: Bool
    }

    /// Repos under the scan roots and T3 Code's worktree folder, each expanded with `git worktree list`
    /// so worktrees outside those folders are found too.
    static func discoverCheckouts(home: String, roots configured: [String]?) -> [Checkout] {
        let fileManager = FileManager.default
        var repos = Set<String>()
        func children(_ folder: String) -> [String] {
            ((try? fileManager.contentsOfDirectory(atPath: folder)) ?? []).map { "\(folder)/\($0)" }
        }
        func considerGitFolder(_ path: String) {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: "\(path)/.git", isDirectory: &isDirectory) else { return }
            if isDirectory.boolValue {
                repos.insert(path)
            } else if let main = mainRepo(ofWorktree: path) {
                repos.insert(main)
            }
        }
        for project in children("\(home)/.t3/worktrees") {
            for worktree in children(project) { considerGitFolder(worktree) }
        }
        // Folders that hold the repos found so far probably hold more.
        var roots = Set((configured ?? defaultRoots).map { ($0 as NSString).expandingTildeInPath })
        for repo in repos { roots.insert((repo as NSString).deletingLastPathComponent) }
        roots.remove(home)
        for root in roots where !root.hasPrefix("\(home)/.t3/worktrees") {
            for child in children(root) { considerGitFolder(child) }
        }
        var seen = Set<String>()
        var checkouts: [Checkout] = []
        for repo in repos.sorted() {
            guard let git = Subprocess.locate("git") else { break }
            let listing = Subprocess.run(git, ["worktree", "list", "--porcelain"], in: repo, timeout: 20)
            for checkout in parseWorktreeList(listing.output, repo: repo) where !seen.contains(checkout.root) {
                seen.insert(checkout.root)
                checkouts.append(checkout)
            }
        }
        return checkouts
    }

    static let defaultRoots = ["~/Developer", "~/Projects", "~/Code", "~/src", "~/Documents/GitHub"]

    static func mainRepo(ofWorktree path: String) -> String? {
        guard let contents = try? String(contentsOfFile: "\(path)/.git", encoding: .utf8),
              let line = contents.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        let gitDir = URL(fileURLWithPath: line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces),
                         relativeTo: URL(fileURLWithPath: path)).standardizedFileURL
        let common = (try? String(contentsOf: gitDir.appendingPathComponent("commondir"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "../.."
        let commonDir = URL(fileURLWithPath: common, relativeTo: gitDir.appendingPathComponent("x")).standardizedFileURL
        guard commonDir.lastPathComponent == ".git" else { return nil }
        return commonDir.deletingLastPathComponent().path
    }

    static func parseWorktreeList(_ output: String, repo: String) -> [Checkout] {
        var checkouts: [Checkout] = []
        for block in output.components(separatedBy: "\n\n") {
            var root: String?
            var branch: String?
            var locked = false
            var skip = false
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { root = String(line.dropFirst("worktree ".count)) }
                if line.hasPrefix("branch refs/heads/") { branch = String(line.dropFirst("branch refs/heads/".count)) }
                if line == "locked" || line.hasPrefix("locked ") { locked = true }
                if line == "bare" || line.hasPrefix("prunable") { skip = true }
            }
            guard let root, !skip, FileManager.default.fileExists(atPath: root) else { continue }
            let standardized = URL(fileURLWithPath: root).standardizedFileURL.path
            checkouts.append(Checkout(root: standardized, repo: repo, isWorktree: standardized != repo,
                                      branch: branch, locked: locked))
        }
        return checkouts
    }

    // MARK: Xcode, simulators and caches

    struct KnownCache {
        var path: String
        var title: String
        var safety: CleanupSafety
        var reason: String
        /// Running tools that use it; while one runs the cache is left alone.
        var users: Set<String>
    }

    static func knownCaches(home: String) -> [KnownCache] {
        let refills = "Downloads that fill up again when needed."
        func cache(_ path: String, _ title: String, _ safety: CleanupSafety = .safe, _ reason: String = refills,
                   users: Set<String> = []) -> KnownCache {
            KnownCache(path: "\(home)/\(path)", title: title, safety: safety, reason: reason, users: users)
        }
        let browsers = "Browsers for automated tests, downloaded again (about 1 GB) the next time a test needs them."
        return [
            cache("Library/Caches/org.swift.swiftpm", "SwiftPM cache", users: ["swift-build", "swift-package", "xcodebuild"]),
            cache("Library/Caches/CocoaPods", "CocoaPods cache", users: ["pod"]),
            cache("Library/Caches/pnpm", "pnpm metadata cache", users: ["pnpm"]),
            cache(".npm/_cacache", "npm cache", users: ["npm"]),
            cache("Library/Caches/Yarn", "Yarn cache", users: ["yarn"]),
            cache("Library/Caches/pip", "pip cache", users: ["pip", "pip3"]),
            cache("Library/Caches/Homebrew", "Homebrew downloads", users: ["brew"]),
            cache("Library/Caches/ReactNative", "React Native cache"),
            cache("Library/Caches/node-gyp", "node-gyp headers"),
            cache("Library/Caches/go-build", "Go build cache", users: ["go"]),
            cache("Library/Caches/ms-playwright", "Playwright browsers", .check, browsers),
            cache("Library/Caches/ms-playwright-mcp", "Playwright MCP browsers", .check, browsers),
            cache(".cache/puppeteer", "Puppeteer browsers", .check, browsers),
        ]
    }

    static func globalItems(home: String, live: LiveFolders, now: Date) -> [CleanupItem] {
        var items: [CleanupItem] = []
        let fileManager = FileManager.default
        func modified(_ path: String) -> Date? {
            (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        func children(_ folder: String) -> [String] {
            ((try? fileManager.contentsOfDirectory(atPath: folder)) ?? []).filter { $0 != ".DS_Store" }.map { "\(folder)/\($0)" }
        }

        // DerivedData: Xcode rebuilds it.
        let derivedData = "\(home)/Library/Developer/Xcode/DerivedData"
        let projects = children(derivedData)
        let derivedBytes = projects.reduce(0) { $0 + DiskUsage.measure($1).reclaimable }
        if derivedBytes >= minimumBytes {
            let busy = live.runs(["Xcode", "xcodebuild"])
            items.append(CleanupItem(
                id: "xcode:\(derivedData)", kind: .xcode, title: "Xcode DerivedData",
                detail: "\(projects.count) projects", path: derivedData, bytes: derivedBytes,
                safety: busy ? .keep : .safe,
                reason: busy ? "Xcode is running." : "Build products and indexes. Xcode rebuilds them on the next build.",
                lastUsed: projects.compactMap(modified).max(), steps: projects.map { .deleteCache(path: $0) }))
        }

        // Device support: debug symbols copied from devices. Keep the newest per platform.
        for platform in ["iOS", "watchOS", "tvOS", "visionOS"] {
            let folder = "\(home)/Library/Developer/Xcode/\(platform) DeviceSupport"
            let versions = children(folder).sorted { (modified($0) ?? .distantPast) > (modified($1) ?? .distantPast) }
            let old = Array(versions.dropFirst())
            let bytes = old.reduce(0) { $0 + DiskUsage.measure($1).reclaimable }
            guard bytes >= minimumBytes else { continue }
            items.append(CleanupItem(
                id: "xcode:\(folder)", kind: .xcode, title: "Older \(platform) device support",
                detail: "\(old.count) versions, newest kept", path: folder, bytes: bytes, safety: .safe,
                reason: "Debug symbols Xcode copied from devices. It copies them again if such a device is connected.",
                lastUsed: old.compactMap(modified).max(), steps: old.map { .deleteCache(path: $0) }))
        }

        items += simulatorItems(home: home, now: now)

        for cache in knownCaches(home: home) where fileManager.fileExists(atPath: cache.path) {
            let bytes = DiskUsage.measure(cache.path).reclaimable
            guard bytes >= minimumBytes else { continue }
            let busy = live.runs(cache.users)
            items.append(CleanupItem(
                id: "cache:\(cache.path)", kind: .cache, title: cache.title,
                detail: (cache.path as NSString).abbreviatingWithTildeInPath, path: cache.path, bytes: bytes,
                safety: busy ? .keep : cache.safety, reason: busy ? "In use by a running tool." : cache.reason,
                lastUsed: modified(cache.path), steps: [.deleteCache(path: cache.path)]))
        }
        for folder in children("\(home)/Library/Caches") where isUpdaterCache(folder) {
            let bytes = DiskUsage.measure(folder).reclaimable
            guard bytes >= minimumBytes else { continue }
            let name = (folder as NSString).lastPathComponent
            items.append(CleanupItem(
                id: "cache:\(folder)", kind: .cache, title: "Downloaded updates (\(name))", detail: "~/Library/Caches/\(name)",
                path: folder, bytes: bytes, safety: .safe, reason: "Installers an app already used to update itself.",
                lastUsed: modified(folder), steps: [.deleteCache(path: folder)]))
        }
        return items
    }

    static func isUpdaterCache(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix("-updater") || name.hasSuffix(".ShipIt")
    }

    struct SimulatorDevice: Decodable {
        var udid: String
        var name: String
        var state: String
        var isAvailable: Bool?
        var lastUsedAt: String?
        var lastBootedAt: String?
    }

    static func simulatorItems(home: String, now: Date) -> [CleanupItem] {
        guard FileManager.default.fileExists(atPath: "\(home)/Library/Developer/CoreSimulator/Devices"),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") else { return [] }
        let listing = Subprocess.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], timeout: 30)
        struct Listing: Decodable { var devices: [String: [SimulatorDevice]] }
        guard listing.succeeded, let parsed = try? JSONDecoder().decode(Listing.self, from: Data(listing.output.utf8)) else { return [] }
        let isoFormatter = ISO8601DateFormatter()
        var items: [CleanupItem] = []
        for (runtime, devices) in parsed.devices {
            let version = runtimeName(runtime)
            for device in devices where device.state != "Booted" {
                let folder = "\(home)/Library/Developer/CoreSimulator/Devices/\(device.udid)"
                let bytes = DiskUsage.measure(folder).reclaimable
                let lastBooted = (device.lastUsedAt ?? device.lastBootedAt).flatMap { isoFormatter.date(from: $0) }
                let title = "\(device.name) (\(version))"
                if device.isAvailable == false {
                    guard bytes >= minimumBytes else { continue }
                    items.append(CleanupItem(
                        id: "simulator:\(device.udid)", kind: .simulator, title: title, detail: "Runtime not installed",
                        path: folder, bytes: bytes, safety: .safe,
                        reason: "Its \(version) runtime is gone, so this simulator can't start anymore.",
                        lastUsed: lastBooted, steps: [.simulator(action: "delete", udid: device.udid)]))
                } else if bytes >= 1_073_741_824, now.timeIntervalSince(lastBooted ?? .distantPast) > 14 * day {
                    let used = lastBooted.map { "last used \(ago(now.timeIntervalSince($0)))" } ?? "never started"
                    items.append(CleanupItem(
                        id: "simulator:\(device.udid)", kind: .simulator, title: title, detail: "Erase · \(used)",
                        path: folder, bytes: bytes, safety: .check,
                        reason: "Erasing removes the apps and data on this simulator. The simulator itself stays.",
                        lastUsed: lastBooted, steps: [.simulator(action: "erase", udid: device.udid)]))
                }
            }
        }
        return items
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-1" -> "iOS 26.1"
    static func runtimeName(_ identifier: String) -> String {
        let last = identifier.split(separator: ".").last.map(String.init) ?? identifier
        var parts = last.split(separator: "-").map(String.init)
        guard parts.count >= 2 else { return last }
        let platform = parts.removeFirst()
        return "\(platform) \(parts.joined(separator: "."))"
    }

    // MARK: Helpers

    static func concurrently<T: Sendable>(_ items: [T], workers: Int, _ body: @Sendable (T) -> Void) {
        guard !items.isEmpty else { return }
        let next = Locked(0)
        DispatchQueue.concurrentPerform(iterations: min(workers, items.count)) { _ in
            while true {
                let index = next.mutate { value -> Int in
                    defer { value += 1 }
                    return value
                }
                guard index < items.count else { return }
                body(items[index])
            }
        }
    }
}

// MARK: - Facts

struct PullRequest: Codable, Sendable, Hashable {
    var number: Int
    var state: String
    var headRefName: String
    var url: String
}

/// Per repo: its default branch and pull requests, read once.
struct RepoFacts: Sendable {
    var defaultBranch: String?
    var pullRequests: [String: PullRequest] = [:]

    static func gather(repo: String) -> RepoFacts {
        guard let git = Subprocess.locate("git") else { return RepoFacts() }
        var facts = RepoFacts()
        let head = Subprocess.run(git, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], in: repo)
        if head.succeeded, let line = head.lines.first {
            facts.defaultBranch = line
        } else {
            facts.defaultBranch = ["origin/main", "origin/master"].first {
                Subprocess.run(git, ["rev-parse", "--verify", "--quiet", $0], in: repo).succeeded
            }
        }
        let remote = Subprocess.run(git, ["remote", "get-url", "origin"], in: repo).output
        if remote.contains("github.com"), let gh = Subprocess.locate("gh") {
            let list = Subprocess.run(gh, ["pr", "list", "--state", "all", "--limit", "500",
                                           "--json", "number,state,headRefName,url"], in: repo, timeout: 30)
            if list.succeeded, let prs = try? JSONDecoder().decode([PullRequest].self, from: Data(list.output.utf8)) {
                // A branch can have several PRs; the newest one says what happened to it.
                for pr in prs.sorted(by: { $0.number < $1.number }) { facts.pullRequests[pr.headRefName] = pr }
            }
        }
        return facts
    }
}

struct CheckoutFacts: Sendable {
    struct Output: Sendable {
        var path: String
        var size: DiskUsage.Size
    }

    var checkout: Janitor.Checkout
    var project: String
    var live: Bool
    var lastActivity: Date
    /// Uncommitted changes or untracked files: `git worktree remove` refuses those, and so do we.
    var dirty: Bool
    /// Ignored files that aren't build output, which removing the worktree would delete.
    var extras: [String]
    var buildOutput: [Output]
    var pullRequest: PullRequest?
    /// HEAD is already in the default branch.
    var mergedIntoDefault: Bool
    /// Only measured when the worktree could be removed.
    var worktreeSize: DiskUsage.Size?
    /// What T3 Code's threads are doing in it. Only asked for worktrees.
    var thread: AgentThreads.Activity = .unknown

    /// How long a worktree must sit unused before it may be removed: a day once T3 Code says its thread is
    /// settled, since nobody is coming back to it, and three days otherwise.
    var worktreeAge: TimeInterval { thread == .settled ? Janitor.day : 3 * Janitor.day }

    /// Why the work in this checkout is safe elsewhere, or nil if it may not be.
    var savedReason: String? {
        if let pr = pullRequest, pr.state == "MERGED" { return "PR #\(pr.number) merged" }
        if let pr = pullRequest, pr.state == "CLOSED" { return "PR #\(pr.number) closed" }
        if mergedIntoDefault { return "Already in the main branch" }
        return nil
    }

    static func gather(_ checkout: Janitor.Checkout, repo: RepoFacts, live: LiveFolders, now: Date,
                       threads: AgentThreads? = nil) -> CheckoutFacts {
        let git = Subprocess.locate("git") ?? "/usr/bin/git"
        let root = checkout.root
        let status = Subprocess.run(git, ["status", "--porcelain", "--untracked-files=normal"], in: root, timeout: 60)
        let ignored = Subprocess.run(git, ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory",
                                           "--no-empty-directory"], in: root, timeout: 60).lines
        var outputs: [Output] = []
        var extras: [String] = []
        for entry in ignored {
            let relative = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
            let name = (relative as NSString).lastPathComponent
            if entry.hasSuffix("/"), Janitor.isBuildOutputName(name) {
                outputs.append(Output(path: "\(root)/\(relative)", size: DiskUsage.measure("\(root)/\(relative)")))
            } else if !Janitor.isDisposable(entry) {
                extras.append(relative)
            }
        }
        var merged = false
        if let target = repo.defaultBranch {
            merged = Subprocess.run(git, ["merge-base", "--is-ancestor", "HEAD", target], in: root).succeeded
        }
        let gitDir = Subprocess.run(git, ["rev-parse", "--absolute-git-dir"], in: root).lines.first ?? "\(root)/.git"
        let markers = ["\(gitDir)/index", "\(gitDir)/HEAD", "\(gitDir)/logs/HEAD", root] + outputs.map(\.path)
        let lastActivity = markers.compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }.max() ?? .distantPast
        var facts = CheckoutFacts(
            checkout: checkout,
            project: (checkout.repo as NSString).lastPathComponent,
            live: live.contains(root), lastActivity: lastActivity,
            dirty: !status.succeeded || !status.output.isEmpty, extras: extras, buildOutput: outputs,
            pullRequest: checkout.branch.flatMap { repo.pullRequests[$0] }, mergedIntoDefault: merged)
        let idle = now.timeIntervalSince(lastActivity)
        if checkout.isWorktree, idle >= Janitor.day, let threads { facts.thread = threads.ask(root, now: now) }
        if checkout.isWorktree, !facts.live, !facts.dirty, idle >= facts.worktreeAge, facts.savedReason != nil {
            // Build output was measured above; don't walk it twice.
            let outputPaths = Set(outputs.map(\.path))
            facts.worktreeSize = outputs.reduce(DiskUsage.measure(root, skipping: outputPaths)) { $0 + $1.size }
        }
        return facts
    }
}

/// Folders processes are working in, and the programs that are running.
struct LiveFolders: Sendable {
    var folders: Set<String>
    var programs: Set<String>

    static func current(home: String) -> LiveFolders {
        var folders = Set<String>()
        var programs = Set<String>()
        for pid in Sys.allPIDs() {
            guard let info = Sys.bsdInfo(pid), info.uid == Sys.currentUID else { continue }
            programs.insert(info.name)
            if let cwd = Sys.cwd(pid), cwd != "/", cwd != home { folders.insert(cwd) }
            let path = Sys.path(pid)
            if !path.isEmpty {
                folders.insert(path)
                programs.insert((path as NSString).lastPathComponent)
            }
        }
        return LiveFolders(folders: folders, programs: programs)
    }

    func contains(_ root: String) -> Bool {
        folders.contains { $0 == root || $0.hasPrefix(root + "/") }
    }

    func runs(_ names: Set<String>) -> Bool { !programs.isDisjoint(with: names) }
}

final class Locked<Value>: @unchecked Sendable {
    private var stored: Value
    private let lock = NSLock()

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    @discardableResult
    func mutate<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&stored) }
    }
}
