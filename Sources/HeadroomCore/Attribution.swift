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
    static let jsCompilers: Set<String> = ["tsc", "webpack", "webpack-cli", "rollup"]
    public static let languageServers: Set<String> = [
        "sourcekit-lsp", "tsserver", "typescript-language-server", "vtsls", "rust-analyzer", "gopls", "pyright",
    ]
    public static let agents: Set<String> = ["claude", "codex", "gemini", "opencode", "aider", "cursor-agent", "amp"]
    public static let scriptHosts: Set<String> = ["node", "bun", "deno"]

    /// Processes whose argv/cwd are worth reading (reading them for every process would be wasteful).
    public static func wantsDetails(_ name: String) -> Bool {
        buildDrivers.contains(name) || languageServers.contains(name) || agents.contains(name) || scriptHosts.contains(name)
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

    static func isBuildDriver(_ process: ProcessSample) -> Bool {
        buildDrivers.contains(process.execName) || isJSBuild(process)
    }
}

public enum Attribution {
    /// Groups raw processes into the things a person would name as the cause:
    /// "an agent's Swift build in worktree X", "Lun Mail", "sourcekit-lsp".
    public static func causes(
        processes: [ProcessSample],
        repo: (String) -> RepoInfo?,
        appBundle: (String) -> String? = Attribution.appBundlePath
    ) -> [Cause] {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })

        func chain(_ process: ProcessSample) -> [ProcessSample] {
            var result = [process]
            var current = process
            while current.ppid > 1, result.count < 64, let parent = byPID[current.ppid], parent.pid != current.pid {
                result.append(parent)
                current = parent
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
        }
        var groups: [String: Group] = [:]

        for process in processes {
            let ancestors = chain(process)
            let agent = ancestors.first { Known.agentName($0) != nil }
            let key: String
            let kind: CauseKind
            let anchor: ProcessSample
            var triggeredBy: ProcessSample?

            if let driver = ancestors.last(where: Known.isBuildDriver) {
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
            } else if let agent {
                key = "agent:\(agent.pid)"
                kind = .agent
                anchor = agent
            } else {
                let owner = byPID[process.responsiblePID] ?? process
                if let bundle = appBundle(owner.path) ?? appBundle(process.path) {
                    key = "app:\(bundle)"
                    kind = .app
                    anchor = owner.pid == process.pid ? process : owner
                } else {
                    key = "proc:\(process.displayName)"
                    kind = isSystem(process) ? .system : .other
                    anchor = process
                }
            }

            var group = groups[key] ?? Group(key: key, kind: kind, anchor: anchor, agent: agent, triggeredBy: triggeredBy)
            group.members.append(process)
            groups[key] = group
        }

        return groups.values.map { group in
            let workDir = workingDirectory(of: group.anchor) ?? group.agent.flatMap(workingDirectory(of:))
            let repoInfo = workDir.flatMap(repo)
            let (title, detail) = labels(group.kind, anchor: group.anchor, agent: group.agent,
                                         triggeredBy: group.triggeredBy, repo: repoInfo,
                                         appPath: group.kind == .app ? appBundle(group.anchor.path) : nil,
                                         memberCount: group.members.count)
            return Cause(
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
                diskWritePerSec: group.members.reduce(0) { $0 + $1.diskWritePerSec }
            )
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

    static func workingDirectory(of process: ProcessSample) -> String? {
        if let args = process.args, let index = args.firstIndex(of: "--package-path"), index + 1 < args.count {
            return args[index + 1]
        }
        if let cwd = process.cwd, cwd != "/" { return cwd }
        return nil
    }

    static func labels(_ kind: CauseKind, anchor: ProcessSample, agent: ProcessSample?, triggeredBy: ProcessSample?,
                       repo: RepoInfo?, appPath: String?, memberCount: Int) -> (String, String) {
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
        case .languageServer:
            return (anchor.execName, context.joined(separator: " · "))
        case .agent:
            let raw = Known.agentName(anchor) ?? anchor.execName
            let name = raw.prefix(1).uppercased() + raw.dropFirst()
            return ("\(name) agent", (repo.map { [$0.project, $0.shortName] } ?? []).joined(separator: " · "))
        case .app:
            let name = appPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? anchor.displayName
            return (name, memberCount == 1 ? "1 process" : "\(memberCount) processes")
        case .system, .other:
            let folder = (anchor.path as NSString).deletingLastPathComponent
            return (anchor.displayName, kind == .system ? "macOS" : (folder.isEmpty ? "" : folder.abbreviatingWithTilde))
        }
    }
}

extension String {
    var abbreviatingWithTilde: String { (self as NSString).abbreviatingWithTildeInPath }
}
