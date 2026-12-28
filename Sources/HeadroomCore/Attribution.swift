import Foundation

/// Names that decide how a process tree is grouped.
public enum Known {
    public static let buildDrivers: Set<String> = [
        "swift-build", "swift-test", "swift-run", "swift-package", "xcodebuild", "cargo", "bazel", "gradle",
    ]
    public static let compilers: Set<String> = [
        "swift-frontend", "swiftc", "swift-driver", "clang", "clang++", "ld", "ld64",
        "rustc", "ibtool", "actool",
    ]
    /// JS tools that compile when run as `<tool> build` (dev servers use the same binaries with `dev`).
    static let jsBuildTools: Set<String> = ["next", "vite", "astro", "nuxt", "turbo", "remix", "svelte-kit"]
    /// JS tools that always compile.
    static let jsCompilers: Set<String> = ["webpack", "webpack-cli", "rollup"]
    public static let languageServers: Set<String> = [
        "sourcekit-lsp", "tsserver", "typescript-language-server", "vtsls", "rust-analyzer", "gopls", "pyright",
    ]
    public static let agents: Set<String> = ["claude", "codex", "gemini", "opencode", "aider", "cursor-agent", "amp"]
    public static let scriptHosts: Set<String> = ["node", "bun", "deno"]
    /// Every process of a booted simulator descends from one of these; its arguments name the device.
    static let simulatorHost = "launchd_sim"
    static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash"]
    static let packageManagers: Set<String> = ["npm", "pnpm", "yarn", "bun", "npm-cli.js", "pnpm.cjs", "yarn.js"]

    /// Processes whose argv/cwd are worth reading (reading them for every process would be wasteful).
    public static func wantsDetails(_ name: String) -> Bool {
        buildDrivers.contains(name) || languageServers.contains(name) || agents.contains(name) || scriptHosts.contains(name)
            || name == simulatorHost
    }

    static func isJSBuild(_ process: ProcessSample) -> Bool {
        guard scriptHosts.contains(process.execName), let args = process.args, args.count > 1 else { return false }
        let tool = (args[1] as NSString).lastPathComponent
        if jsCompilers.contains(tool) { return !args.dropFirst(2).contains("--watch") && !args.dropFirst(2).contains("-w") }
        return jsBuildTools.contains(tool) && args.dropFirst(2).first == "build"
    }

    /// `claude` runs as its own binary; node-based agents run as `node …/bin/codex`.
    static func agentName(_ process: ProcessSample) -> String? {
        if agents.contains(process.execName) { return process.execName }
        guard scriptHosts.contains(process.execName), let args = process.args, args.count > 1 else { return nil }
        let script = (args[1] as NSString).lastPathComponent
        return agents.contains(script) ? script : nil
    }

    /// What a test run or a type check is, from the words of its command: "Tests", "Type check", or nil. The gate
    /// asks the same of a command before it starts, so the two agree on what takes a slot.
    static func check(_ words: [String]) -> String? {
        guard let first = words.first else { return nil }
        let tool = (first as NSString).lastPathComponent
        let rest = words.dropFirst()
        switch tool {
        case "tsc": return Set(rest).isDisjoint(with: ["-w", "--watch", "-v", "--version", "--init", "-h", "--help", "--showConfig"]) ? "Type check" : nil
        case "jest", "jest.js", "vitest", "vitest.mjs", "mocha", "mocha.js":
            return Set(rest).isDisjoint(with: ["--watch", "--watchAll", "watch", "--ui", "--version", "--help", "--listTests", "--showConfig"]) ? "Tests" : nil
        case "playwright", "playwright-core": return rest.first == "test" && !rest.contains("--ui") && !rest.contains("--list") ? "Tests" : nil
        default: return nil
        }
    }

    /// Whether a test run names the files it is for, as an agent does while it works on one.
    static func isNarrow(_ words: [String]) -> Bool {
        words.dropFirst().contains { word in
            !word.hasPrefix("-") && word.range(of: #"\.(test|spec|e2e)\.|__tests__/\S+\.|\.[cm]?[jt]sx?(:\d+)?$"#, options: .regularExpression) != nil
                && word.range(of: #"\.config\."#, options: .regularExpression) == nil
        }
    }

    /// The command of a test run or type check, without the `node` in front, or nil for any other process.
    static func checkWords(_ process: ProcessSample) -> [String]? {
        guard scriptHosts.contains(process.execName), let args = process.args, let first = args.first else { return nil }
        // Vitest renames itself to "node (vitest)" and drops the rest.
        if first.hasPrefix("node (vitest") { return ["vitest"] }
        let words = Array(args.dropFirst())
        return check(words) == nil ? nil : words
    }

    /// A build driver that compiles and nothing else. `swift test`, `cargo test`, `xcodebuild test` and `swift run`
    /// go on to run something with time limits, or that a person looks at.
    static func onlyCompiles(_ process: ProcessSample) -> Bool {
        let words = Set(process.args?.dropFirst() ?? [])
        switch process.execName {
        case "swift-build": return true
        case "cargo": return !words.isDisjoint(with: ["build", "check", "clippy", "b", "c"])
        case "xcodebuild": return process.args != nil && words.isDisjoint(with: ["test", "test-without-building"])
        default: return compilers.contains(process.execName) || isJSBuild(process)
        }
    }

    static func isBuildDriver(_ process: ProcessSample) -> Bool {
        buildDrivers.contains(process.execName) || isJSBuild(process)
    }

    /// A headless browser that tests or screenshots drive. Playwright and Puppeteer keep theirs in their own
    /// folders; the kernel cuts process names at 16 characters, hence the prefix.
    static func isTestBrowser(_ process: ProcessSample) -> Bool {
        process.execName.hasPrefix("chrome-headless") || process.path.contains("/ms-playwright/")
            || process.path.contains("/puppeteer/") || process.path.contains("Chrome for Testing")
            // Where a project keeps Playwright's browsers to itself.
            || process.path.contains("/playwright-core/.local-browsers/")
    }

    /// The version of a browser a process belongs to: the path up to "webkit-2388".
    static func browserFolder(_ process: ProcessSample) -> String? {
        process.path.range(of: #"^.*?/webkit-[^/]+/"#, options: .regularExpression).map { String(process.path[$0]) }
    }

    /// Whether an app lies in a temporary folder, where agents put the copies they compare and nobody keeps an app.
    /// Not where macOS runs a freshly downloaded app from.
    static func isTemporary(_ bundle: String) -> Bool {
        let path = bundle.hasPrefix("/private/") ? String(bundle.dropFirst("/private".count)) : bundle
        return (path.hasPrefix("/tmp/") || path.hasPrefix("/var/folders/")) && !path.contains("/AppTranslocation/")
    }

    /// `next dev`, `vite`, `npm run dev` and what they fork. Next renames its worker to "next-server (v…)".
    static func isDevServer(_ process: ProcessSample) -> Bool {
        guard scriptHosts.contains(process.execName), let args = process.args, let first = args.first else { return false }
        if first.hasPrefix("next-server") { return true }
        // npm rewrites its title, so its whole command can arrive as one argument.
        let words = args.prefix(5).flatMap { $0.split(separator: " ") }.map { (String($0) as NSString).lastPathComponent }
        // The tool is the first word, or the second after `node`.
        let head = words.prefix(2)
        let rest = Set(words.dropFirst())
        if head.contains(where: ["vite", "webpack-dev-server"].contains) { return !rest.contains("build") }
        if head.contains(where: jsBuildTools.contains) { return !Set(rest).isDisjoint(with: ["dev", "start", "preview", "serve"]) }
        if head.contains(where: packageManagers.contains) { return !Set(rest).isDisjoint(with: ["dev", "start", "serve"]) }
        return false
    }
}

public enum Attribution {
    /// Groups raw processes into the things a person would name as the cause:
    /// "an agent's Swift build in worktree X", "Mail", "sourcekit-lsp".
    public static func causes(
        processes: [ProcessSample],
        repo: (String) -> RepoInfo?,
        appBundle: (String) -> String? = Attribution.appBundlePath,
        simulator: (String) -> String? = Attribution.simulatorName
    ) -> [Cause] {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })

        // Playwright's WebKit does its work in helpers launchd starts, and macOS holds the app the agent lives in
        // answerable for them. So they go with the youngest browser that was there before them, from the same folder.
        let browsers = processes.filter { $0.ppid > 1 && Known.isTestBrowser($0) }
        func browser(of helper: ProcessSample) -> ProcessSample? {
            if let owner = byPID[helper.responsiblePID], owner.pid != helper.pid, Known.isTestBrowser(owner) { return owner }
            let folder = Known.browserFolder(helper)
            return browsers.filter { $0.age >= helper.age - 1 && Known.browserFolder($0) == folder }.min { ($0.age, $0.pid) < ($1.age, $1.pid) }
        }

        func chain(_ process: ProcessSample) -> [ProcessSample] {
            var result = [process]
            var current = process
            while result.count < 64 {
                let next = current.ppid > 1 ? byPID[current.ppid]
                    : Known.isTestBrowser(current) ? browser(of: current) ?? byPID[current.responsiblePID] : nil
                guard let next, !result.contains(where: { $0.pid == next.pid }) else { break }
                result.append(next)
                current = next
            }
            return result
        }

        struct Group {
            var key: String
            var kind: CauseKind
            var anchor: ProcessSample
            var agent: ProcessSample?
            var triggeredBy: ProcessSample?
            var members: [ProcessSample] = []
            var tasks: [Int32: [Int32]] = [:]
        }
        var groups: [String: Group] = [:]

        for process in processes {
            let ancestors = chain(process)
            let agent = ancestors.first { Known.agentName($0) != nil }
            let key: String
            let kind: CauseKind
            let anchor: ProcessSample
            var triggeredBy: ProcessSample?
            var task: Int32?

            if let host = ancestors.last(where: { $0.execName == Known.simulatorHost }) {
                // A simulator is hundreds of small processes; one by one they say nothing.
                key = "sim:\(simulatorID(host) ?? String(host.pid))"
                kind = .simulator
                anchor = host
            } else if let driver = ancestors.last(where: Known.isBuildDriver) {
                key = "build:\(driver.pid)"
                kind = .build
                anchor = driver
                let driverIndex = ancestors.firstIndex(of: driver) ?? 0
                triggeredBy = ancestors.dropFirst(driverIndex).first { Known.languageServers.contains($0.execName) }
            } else if let compiler = ancestors.last(where: { Known.compilers.contains($0.execName) }) {
                key = "build:\(compiler.pid)"
                kind = .build
                anchor = compiler
            } else if let server = ancestors.last(where: { Known.languageServers.contains($0.execName) }) {
                key = "lsp:\(server.pid)"
                kind = .languageServer
                anchor = server
            } else if let browser = ancestors.last(where: Known.isTestBrowser) {
                key = "browser:\(browser.pid)"
                kind = .browser
                anchor = browser
            } else if let server = ancestors.last(where: Known.isDevServer) {
                // One per checkout: `npm run dev` and the server it forks, however they were started.
                let root = workingDirectory(of: server).flatMap(repo)?.root
                key = "server:\(root ?? String(server.pid))"
                kind = .server
                anchor = server
            } else if let run = ancestors.last(where: { Known.checkWords($0) != nil }) {
                key = "check:\(run.pid)"
                kind = .check
                anchor = run
            } else if let agent {
                key = "agent:\(agent.pid)"
                kind = .agent
                anchor = agent
                // An agent runs its commands through a shell; what it starts directly are its own helpers.
                // The shell itself only waits, and the agent's own watchdog is a shell too, so neither counts.
                if let index = ancestors.firstIndex(of: agent), index > 1 {
                    task = Known.shells.contains(ancestors[index - 1].execName) ? ancestors[index - 1].pid : nil
                }
            } else if let script = ancestors.last(where: { Known.scriptHosts.contains($0.execName) }),
                      let root = workingDirectory(of: script).flatMap(repo)?.root {
                // A script someone left running in a checkout is that checkout's, not the terminal's or the editor's.
                key = "server:\(root)"
                kind = .server
                anchor = script
            } else {
                let owner = byPID[process.responsiblePID] ?? process
                if let bundle = appBundle(owner.path) ?? appBundle(process.path) {
                    // One in a main checkout is as likely the person's own build, so it stays an app.
                    let isTest = Known.isTemporary(bundle) || repo((bundle as NSString).deletingLastPathComponent)?.isWorktree == true
                    key = "app:\(bundle)"
                    kind = isTest ? .testApp : .app
                    anchor = owner.pid == process.pid ? process : owner
                } else {
                    key = "proc:\(process.displayName)"
                    kind = isSystem(process) ? .system : .other
                    anchor = process
                }
            }

            var group = groups[key] ?? Group(key: key, kind: kind, anchor: anchor, agent: agent, triggeredBy: triggeredBy)
            group.members.append(process)
            if let task { group.tasks[task, default: []].append(process.pid) }
            groups[key] = group
        }

        return groups.values.map { group in
            // An opened app works in "/"; the checkout it was built in is where it lies.
            let workDir = group.kind == .testApp ? appBundle(group.anchor.path).map { ($0 as NSString).deletingLastPathComponent }
                : workingDirectory(of: group.anchor) ?? group.agent.flatMap(workingDirectory(of:))
            let repoInfo = workDir.flatMap(repo)
            var (title, detail) = labels(group.kind, anchor: group.anchor, agent: group.agent,
                                         triggeredBy: group.triggeredBy, repo: repoInfo,
                                         appPath: group.kind == .app || group.kind == .testApp ? appBundle(group.anchor.path) : nil,
                                         memberCount: group.members.count,
                                         devServer: group.members.contains(where: Known.isDevServer))
            let apps = group.kind == .simulator ? simulatorApps(group.members) : (names: [], cpu: 0)
            if group.kind == .simulator {
                if let name = simulatorID(group.anchor).flatMap(simulator) {
                    title = name.localizedCaseInsensitiveContains("simulator") ? name : "\(name) simulator"
                }
                detail = apps.names.isEmpty ? "No app open" : "\(apps.names.prefix(2).joined(separator: ", ")) open"
            }
            var cause = Cause(
                id: group.key,
                kind: group.kind,
                title: title,
                detail: detail,
                anchorPID: group.anchor.pid,
                pids: group.members.map(\.pid).sorted(),
                repo: repoInfo,
                agentName: group.agent.flatMap(Known.agentName),
                appPath: group.kind == .app ? appBundle(group.anchor.path) : nil,
                footprint: group.members.reduce(0) { $0 + $1.footprint },
                cpuPercent: group.members.reduce(0) { $0 + $1.cpuPercent },
                diskWritePerSec: group.members.reduce(0) { $0 + $1.diskWritePerSec },
                agentPID: group.agent?.pid,
                directory: workDir,
                taskPIDs: group.tasks.values.flatMap { $0 }.sorted(),
                // An app left open does nothing; one somebody or some test is using keeps the processor a little busy.
                clients: apps.cpu >= Simulators.busyCPU ? apps.names.count : 0,
                // An app's age is how long it has been open.
                age: group.kind == .simulator || group.kind == .app ? group.anchor.age : 0,
                parts: group.members.sorted { ($0.footprint, $0.pid) > ($1.footprint, $1.pid) }.prefix(6).map {
                    ProcessPart(pid: $0.pid, name: $0.displayName, footprint: $0.footprint, cpuPercent: $0.cpuPercent)
                },
                watts: group.members.reduce(0) { $0 + $1.watts },
                compilingPIDs: group.kind == .check
                    ? Known.checkWords(group.anchor).flatMap(Known.check) == "Type check" ? group.members.map(\.pid).sorted() : []
                    : group.kind != .build ? []
                    : group.members.filter { Known.onlyCompiles(group.anchor) || Known.compilers.contains($0.execName) }.map(\.pid).sorted(),
                isNarrow: Known.checkWords(group.anchor).map(Known.isNarrow) ?? false
            )
            cause.tasks = group.tasks
            return cause
        }
        .sorted { ($0.footprint, $0.cpuPercent) > ($1.footprint, $1.cpuPercent) }
    }

    /// Causes that host coding agents (T3 Code, a terminal, an editor). Quitting one kills the agents' work.
    public static func agentHostIDs(causes: [Cause], processes: [ProcessSample]) -> Set<String> {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let causeByPID = Dictionary(causes.flatMap { cause in cause.pids.map { ($0, cause.id) } }, uniquingKeysWith: { a, _ in a })
        return Set(causes.filter { $0.kind == .agent }.compactMap { agent in
            byPID[agent.anchorPID].flatMap { causeByPID[$0.ppid] }
        })
    }

    static func isSystem(_ process: ProcessSample) -> Bool {
        process.uid == 0 || process.path.hasPrefix("/System/") || process.path.hasPrefix("/usr/")
            || process.path.hasPrefix("/Library/Apple/") || process.path.isEmpty
    }

    /// Outermost `.app` bundle in a path, so helpers inside an app count toward the app.
    public static func appBundlePath(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<range.lowerBound]) + ".app"
        // System XPC services live in frameworks, not apps; those are attributed via the responsible pid.
        return bundle.hasPrefix("/System/Library/Frameworks") ? nil : bundle
    }

    /// The device a simulator's launchd serves, from the path it was started with.
    static func simulatorID(_ process: ProcessSample) -> String? {
        let text = ([process.path] + (process.args ?? [])).joined(separator: " ")
        guard let range = text.range(of: "/CoreSimulator/Devices/") else { return nil }
        let id = text[range.upperBound...].prefix { $0 != "/" && $0 != " " }
        return id.isEmpty ? nil : String(id)
    }

    /// The apps someone installed that are open in a simulator, as opposed to what iOS runs by itself, and
    /// the CPU they use together.
    static func simulatorApps(_ members: [ProcessSample]) -> (names: [String], cpu: Double) {
        var names = Set<String>()
        var cpu = 0.0
        for process in members where process.path.contains("/data/Containers/Bundle/Application/") {
            let bundle = appBundlePath(process.path).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            names.insert(bundle ?? process.displayName)
            cpu += process.cpuPercent
        }
        return (names.sorted(), cpu)
    }

    /// What the person called the device: "iPhone 17 Pro".
    public static func simulatorName(_ id: String) -> String? {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(id)/device.plist")
        guard let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["name"] as? String
    }

    static func workingDirectory(of process: ProcessSample) -> String? {
        if let args = process.args, let index = args.firstIndex(of: "--package-path"), index + 1 < args.count {
            return args[index + 1]
        }
        if let cwd = process.cwd, cwd != "/" { return cwd }
        return nil
    }

    static func labels(_ kind: CauseKind, anchor: ProcessSample, agent: ProcessSample?, triggeredBy: ProcessSample?,
                       repo: RepoInfo?, appPath: String?, memberCount: Int, devServer: Bool = false) -> (String, String) {
        var context: [String] = []
        if let repo {
            context.append(repo.project)
            context.append(repo.shortName)
        }
        if let agent, let name = Known.agentName(agent) { context.append("\(name) agent") }

        switch kind {
        case .build:
            let title: String
            switch anchor.execName {
            case "swift-build", "swift-test", "swift-run", "swift-package", "swift-frontend", "swift-driver", "swiftc":
                title = triggeredBy != nil ? "Swift index build" : (anchor.execName == "swift-test" ? "Swift tests" : "Swift build")
            case "xcodebuild": title = "Xcode build"
            case "cargo", "rustc": title = "Rust build"
            default:
                title = Known.scriptHosts.contains(anchor.execName) ? "JS build" : "\(anchor.displayName) build"
            }
            if let triggeredBy { context.append("by \(triggeredBy.execName)") }
            return (title, context.joined(separator: " · "))
        case .check:
            return (Known.checkWords(anchor).flatMap(Known.check) ?? "Tests", context.joined(separator: " · "))
        case .languageServer:
            return (anchor.execName, context.joined(separator: " · "))
        case .browser:
            return ("Test browser", context.joined(separator: " · "))
        case .server:
            return (devServer ? "Dev server" : "Scripts", context.joined(separator: " · "))
        case .agent:
            let raw = Known.agentName(anchor) ?? anchor.execName
            let name = raw.prefix(1).uppercased() + raw.dropFirst()
            return ("\(name) agent", (repo.map { [$0.project, $0.shortName] } ?? []).joined(separator: " · "))
        case .app:
            let name = appPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? anchor.displayName
            return (name, memberCount == 1 ? "1 process" : "\(memberCount) processes")
        case .testApp:
            let name = appPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? anchor.displayName
            return ("\(name) test copy", context.joined(separator: " · "))
        case .simulator:
            return ("iOS simulator", "")
        case .system, .other:
            let folder = (anchor.path as NSString).deletingLastPathComponent
            return (anchor.displayName, kind == .system ? "macOS" : (folder.isEmpty ? "" : folder.abbreviatingWithTilde))
        }
    }
}

extension String {
    var abbreviatingWithTilde: String { (self as NSString).abbreviatingWithTildeInPath }
}
