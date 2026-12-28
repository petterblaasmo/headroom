import Foundation
import HeadroomCore

let usage = """
usage: headroom <command>

  status [--json]          What is slowing the Mac down right now
  explain [--effort LEVEL] Ask Claude why, and what to do (default effort: medium)
  set-key                  Store an Anthropic API key in the keychain (reads stdin)
  delete-key               Remove the stored key (Headroom then uses Claude Code)
  gate                     Claude Code PreToolUse hook: hold heavy builds until a slot is free
  gate-status              Show build slots, reservations and waiting agents
  gate-pass <name>|--all   Let the waiting builds of a project start now
  install-hook             Add the gate hook to Claude Code's settings.json
  uninstall-hook           Remove it again
  mcp                      MCP server (stdio) with a machine_status tool for agents
  disk [--json] [--cached] Find space to free: finished worktrees, build output, caches
  disk --advise            Also ask Claude what to remove
  clean PATH|ID… [--yes]   Remove items from the last disk scan (dry run without --yes)
  clean --safe [--yes]     Remove everything the last scan marked safe
  ask QUESTION             Ask Claude about this Mac, using the recorded history
  heat [--days N]          Average watts and time spent hot, day by day (default: 14)
  history [--hours N]      Show the minute history the app has recorded (default: 1 hour)
"""

func statusText(_ snapshot: Snapshot) -> String {
    var lines: [String] = []
    func print(_ line: String = "") { lines.append(line) }
    let s = snapshot.system
    print("Headroom: \(snapshot.severity.label.uppercased())")
    print("Memory  \(Format.bytes(s.usedMemory)) of \(Format.bytes(s.physicalMemory)) used · pressure \(s.pressure.rawValue) · "
        + "swap \(Format.bytes(s.swapUsed)) of \(Format.bytes(s.swapTotal)) (\(Format.rate(s.swapPerSec)))")
    print("CPU     \(Format.percent(s.cpuUser)) user · \(Format.percent(s.cpuSystem)) kernel · load \(String(format: "%.0f", s.loadAverage)) on \(s.cores) cores")
    print("Disk    \(Format.bytes(s.diskFree)) free of \(Format.bytes(s.diskTotal)) · I/O \(Format.rate(s.diskReadPerSec + s.diskWritePerSec)) · "
        + "\(Format.bytes(UInt64(s.writtenPerDay)))/day written since boot")
    if let heat = s.heatLine { print("Heat    \(heat)") }
    if !snapshot.findings.isEmpty {
        print("\nFindings")
        for finding in snapshot.findings {
            let mark = finding.severity == .critical ? "!!" : finding.severity == .warning ? " !" : " ·"
            print("\(mark) \(finding.title)\n   \(finding.detail)")
        }
    }
    print("\nUsing the most")
    for cause in snapshot.causes.prefix(10) {
        let memory = Format.bytes(cause.footprint).padding(toLength: 8, withPad: " ", startingAt: 0)
        let cpu = Format.cpu(cause.cpuPercent).padding(toLength: 6, withPad: " ", startingAt: 0)
        let detail = cause.detail.isEmpty ? "" : " · \(cause.detail)"
        print("  \(memory) \(cpu) \(cause.title)\(detail)")
    }
    let hot = snapshot.heatSources().filter { $0.watts >= 0.5 }.prefix(6)
    if !hot.isEmpty {
        print("\nMaking the heat")
        for source in hot { print("  \(Format.watts(source.watts).padding(toLength: 8, withPad: " ", startingAt: 0)) \(source.title)") }
        if let rest = snapshot.unnamedWatts {
            print("  \(Format.watts(rest).padding(toLength: 8, withPad: " ", startingAt: 0)) macOS, the screen and the rest")
        }
    }
    let settings = HeadroomSettings.load()
    if settings.gateEnabled {
        let state = BuildGate.readState()
        print("\nBuild gate: \(snapshot.builds.count) of \(settings.maxConcurrentBuilds) slots used, tests: \(snapshot.checks.count) of \(settings.checksAtOnce), \(state.waiting.count) waiting")
    }
    return lines.joined(separator: "\n")
}

func status(json: Bool) async {
    let monitor = Monitor()
    _ = await monitor.sample()
    try? await Task.sleep(for: .seconds(1))
    let snapshot = await monitor.sample()
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) { FileHandle.standardOutput.write(data) }
        print()
    } else {
        print(statusText(snapshot))
    }
}

func explain(effort: String) async {
    guard let backend = DiagnosisService.backend() else {
        FileHandle.standardError.write(Data("\(DiagnosisError.noBackend.localizedDescription)\n".utf8))
        exit(1)
    }
    let monitor = Monitor()
    var samples: [SystemStats] = []
    for _ in 0..<3 {
        samples.append(await monitor.sample().system)
        try? await Task.sleep(for: .seconds(1))
    }
    let snapshot = await monitor.sample()
    samples.append(snapshot.system)
    print("Asking \(backend.name)…")
    do {
        let diagnosis = try await DiagnosisService.diagnose(snapshot: snapshot, trend: TrendSummary(samples), paused: [],
                                                            disk: DiskReport.load(), effort: effort, backend: backend)
        print("\n\(diagnosis.headline)\n\n\(diagnosis.explanation)")
        let actions = diagnosis.validated(against: snapshot)
        if !actions.isEmpty {
            print("\nSuggested")
            for action in actions { print("  • \(action.label)") }
        }
        if !diagnosis.prevention.isEmpty {
            print("\nNext time")
            for tip in diagnosis.prevention { print("  • \(tip)") }
        }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

/// The PreToolUse hook. Every failure path exits 0 with no output, so a Headroom bug never blocks an agent.
func gate() async {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let json = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
          json["tool_name"] as? String == "Bash",
          let command = (json["tool_input"] as? [String: Any])?["command"] as? String,
          let heavy = BuildGate.heavy(command) else { exit(0) }
    let settings = HeadroomSettings.load()
    guard settings.gateEnabled, ProcessInfo.processInfo.environment["HEADROOM_GATE"] != "off" else { exit(0) }

    let cwd = json["cwd"] as? String ?? ""
    // A project the person told Headroom to leave alone never waits.
    guard !settings.leavesAlone(BuildGate.project(cwd: cwd)) else { exit(0) }
    var ticket = BuildGate.Ticket(pid: getpid(), cwd: cwd, command: String(command.prefix(200)),
                                  build: String(heavy.part.prefix(60)), title: BuildGate.title(cwd: cwd), lane: heavy.lane)
    let longestWait = settings.longestWait(heavy.lane)
    let what = heavy.lane == .build ? "build" : "test run"
    let monitor = Monitor(thresholds: settings.thresholds)
    let started = Date()
    var reason = ""
    var passed = false
    var ahead = 0
    while true {
        let snapshot = await monitor.quickSample()
        guard let verdict = try? BuildGate.withState({ state -> BuildGate.Verdict in
            let verdict = BuildGate.decide(ticket: ticket, state: state, runningBuilds: heavy.lane == .build ? snapshot.builds : snapshot.checks,
                                           pressure: snapshot.system.pressure, settings: settings)
            passed = state.passes?.contains(ticket.id) == true
            ahead = state.waiting.filter { $0.line == heavy.lane }.prefix { $0.id != ticket.id }.count
            state.passes?.removeAll { $0 == ticket.id }
            state.waiting.removeAll { $0.id == ticket.id }
            switch verdict {
            case .admit:
                var reservation = ticket
                reservation.since = Date()
                state.reservations.append(reservation)
            case .wait(let why):
                ticket.reason = why
                if Date().timeIntervalSince(started) < longestWait {
                    state.enqueue(ticket)
                }
            }
            return verdict
        }) else { exit(0) }

        let waited = Date().timeIntervalSince(started)
        switch verdict {
        case .admit:
            // Only when the gate itself made it wait; a slow sample is not worth telling the agent about.
            if waited > 5, !reason.isEmpty {
                recordHold(ticket, started: started, waited: waited, note: passed ? "let through by you" : reason)
                let end = passed ? "The user then let it through." : "It ran once a slot was free."
                hookOutput(["additionalContext": "Headroom held this \(what) for \(Format.duration(waited)) because \(reason). \(end)"])
            }
            exit(0)
        case let .wait(why):
            reason = why
            // Asked once, and only for a build that has to wait: it costs T3 Code a fraction of a second.
            if ticket.fromPerson == nil {
                ticket.fromPerson = ProcessInfo.processInfo.environment["T3CODE_THREAD_ID"]
                    .flatMap(AgentThreads.startedByPerson) ?? false
            }
            if waited >= longestWait {
                if BuildGate.runsAfterLongestWait(snapshot.system) {
                    _ = try? BuildGate.withState { state in
                        var reservation = ticket
                        reservation.since = Date()
                        state.reservations.append(reservation)
                    }
                    recordHold(ticket, started: started, waited: waited, note: "\(why), then run since memory kept up")
                    hookOutput(["additionalContext": "Headroom held this \(what) for \(Format.duration(waited)) because \(why). "
                        + "It then ran anyway, since memory was keeping up."])
                    exit(0)
                }
                let place = ahead > 0 ? " \(ahead) other \(what)\(ahead == 1 ? " was" : "s were") queued ahead of it." : ""
                recordHold(ticket, started: started, waited: waited, note: "\(why), then told to try again")
                hookOutput([
                    "permissionDecision": "deny",
                    "permissionDecisionReason": "Headroom's build gate held this \(what) for \(Format.duration(waited)): \(why), "
                        + "and memory is short.\(place) Do work that needs no build first, then run it again, "
                        + "or ask the user to let it through in Headroom.",
                ])
                exit(0)
            }
            try? await Task.sleep(for: .seconds(4))
        }
    }
}

/// Writes the wait into the day's record, for the menu's tally. Best effort: the gate never fails over it.
func recordHold(_ ticket: BuildGate.Ticket, started: Date, waited: TimeInterval, note: String) {
    // Which builds held the slots is in the note's brackets; the row has room for the count only.
    let short = note.replacingOccurrences(of: #" \([^)]*\)"#, with: "", options: .regularExpression)
    History()?.record(HistoryEvent(at: started, kind: .hold, subject: ticket.name, seconds: waited, note: short))
}

func hookOutput(_ fields: [String: String]) {
    var specific: [String: String] = ["hookEventName": "PreToolUse"]
    specific.merge(fields) { _, new in new }
    if let data = try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": specific], options: [.withoutEscapingSlashes]) {
        FileHandle.standardOutput.write(data)
    }
}

func gateStatus() async {
    let settings = HeadroomSettings.load()
    let snapshot = await Monitor().quickSample()
    let state = BuildGate.readState()
    print("Build gate \(settings.gateEnabled ? "on" : "off"): \(snapshot.builds.count) running, \(state.reservations.count) starting, "
        + "\(settings.maxConcurrentBuilds) allowed, waits up to \(Format.duration(Double(settings.maxWaitSeconds)))")
    print("Tests: \(snapshot.checks.count) running, \(settings.checksAtOnce) allowed, waits up to \(Format.duration(settings.longestWait(.check)))")
    for build in snapshot.builds + snapshot.checks { print("  running   \(build.title) · \(build.detail)") }
    for ticket in state.reservations { print("  starting  \(ticket.command) (\(ticket.cwd))") }
    for ticket in state.waiting { print("  waiting   \(ticket.command) (\(ticket.cwd)), since \(ticket.since.formatted(date: .omitted, time: .standard))") }
}

/// Minimal MCP server over stdio (newline-delimited JSON-RPC) exposing one read-only tool.
func mcp() async {
    func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
    let monitor = Monitor(thresholds: HeadroomSettings.load().thresholds)
    _ = await monitor.sample()
    while let line = readLine() {
        guard let request = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let method = request["method"] as? String else { continue }
        guard let id = request["id"] else { continue } // notifications need no reply
        switch method {
        case "initialize":
            let params = request["params"] as? [String: Any]
            send(["jsonrpc": "2.0", "id": id, "result": [
                "protocolVersion": params?["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "headroom", "version": "0.1"],
            ]])
        case "ping":
            send(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
        case "tools/list":
            send(["jsonrpc": "2.0", "id": id, "result": ["tools": [[
                "name": "machine_status",
                "description": "Memory, swap, CPU and disk pressure on this Mac, what is causing it, and how many build slots are free. "
                    + "Check before starting a heavy build or test run, especially when other agents are working in parallel.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
            ]]]])
        case "tools/call":
            try? await Task.sleep(for: .seconds(1)) // rates need two samples a moment apart
            let snapshot = await monitor.sample()
            send(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": statusText(snapshot)]]]])
        default:
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method \(method)"]])
        }
    }
}

func cliPath() -> String {
    let link = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/headroom").path
    if FileManager.default.isExecutableFile(atPath: link) { return link }
    return URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
}

func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func diskText(_ report: DiskReport) -> String {
    var lines: [String] = []
    lines.append("Disk: \(Format.bytes(report.freeBytes)) free of \(Format.bytes(report.totalBytes)) · "
        + "\(report.checkouts) checkouts scanned in \(Format.duration(report.duration))")
    lines.append("Safe to remove \(Format.bytes(report.bytes(.safe))) · check first \(Format.bytes(report.bytes(.check))) · "
        + "in use \(Format.bytes(report.bytes(.keep))) (kept)")
    for (safety, heading) in [(CleanupSafety.safe, "Safe"), (.check, "Check first")] {
        let items = report.items(safety)
        guard !items.isEmpty else { continue }
        lines.append("\n\(heading)")
        for item in items {
            let size = Format.bytes(item.bytes).padding(toLength: 8, withPad: " ", startingAt: 0)
            let action = item.kind == .worktree ? "remove worktree" : item.kind == .simulator ? "simulator" : "delete"
            lines.append("  \(size) \(item.title) · \(action) · \(item.detail)")
            lines.append("           \(item.reason)")
            lines.append("           \((item.path as NSString).abbreviatingWithTildeInPath)")
        }
    }
    return lines.joined(separator: "\n")
}

func scanDisk() -> DiskReport {
    let isTerminal = isatty(STDERR_FILENO) == 1
    let report = Janitor.scan { progress in
        guard isTerminal else { return }
        FileHandle.standardError.write(Data("\r\u{1B}[KScanning \(progress.done)/\(progress.total)".utf8))
    }
    if isTerminal { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
    report.save()
    return report
}

func disk(json: Bool, cached: Bool, advise: Bool) async {
    let report = (cached ? DiskReport.load() : nil) ?? scanDisk()
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(report) { FileHandle.standardOutput.write(data) }
        print()
    } else {
        print(diskText(report))
    }
    guard advise else { return }
    guard let backend = DiagnosisService.backend() else {
        FileHandle.standardError.write(Data("\(DiagnosisError.noBackend.localizedDescription)\n".utf8))
        exit(1)
    }
    print("\nAsking \(backend.name)…")
    do {
        let advice = try await DiagnosisService.adviseCleanup(report: report, effort: DiagnosisSettings().manualEffort,
                                                              backend: backend)
        print("\n\(advice.headline)\n\n\(advice.explanation)")
        let picks = advice.validated(against: report)
        if !picks.isEmpty {
            let total = picks.compactMap { report.item($0.id)?.bytes }.reduce(0, +)
            print("\nRemove (\(Format.bytes(total)))")
            for pick in picks {
                guard let item = report.item(pick.id) else { continue }
                print("  • \(item.title) · \(Format.bytes(item.bytes)) · \(pick.why)")
            }
            print("\nheadroom clean \(picks.compactMap { report.item($0.id).map { shellQuote($0.path) } }.joined(separator: " ")) --yes")
        }
        for caution in advice.cautions { print("  ! \(caution)") }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

func shellQuote(_ value: String) -> String {
    value.allSatisfy { $0.isLetter || $0.isNumber || "/._-~".contains($0) } ? value : "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
}

func clean(_ arguments: [String]) {
    guard let report = DiskReport.load() else {
        FileHandle.standardError.write(Data("No scan yet. Run `headroom disk` first.\n".utf8))
        exit(1)
    }
    let confirmed = arguments.contains("--yes")
    let wanted = arguments.filter { !$0.hasPrefix("--") }.map { ($0 as NSString).expandingTildeInPath }
    var items: [CleanupItem] = []
    if arguments.contains("--safe") { items += report.items(.safe) }
    for value in wanted {
        let standardized = URL(fileURLWithPath: value).standardizedFileURL.path
        guard let item = report.item(value) ?? report.items.first(where: { $0.path == standardized }) else {
            FileHandle.standardError.write(Data("Not in the last scan: \(value)\n".utf8))
            exit(1)
        }
        guard item.safety != .keep else {
            FileHandle.standardError.write(Data("In use, so it stays: \(item.title)\n".utf8))
            exit(1)
        }
        if !items.contains(item) { items.append(item) }
    }
    guard !items.isEmpty else {
        FileHandle.standardError.write(Data((usage + "\n").utf8))
        exit(64)
    }
    let total = items.reduce(0) { $0 + $1.bytes }
    print("\(confirmed ? "Removing" : "Would remove") \(items.count) items, about \(Format.bytes(total)):")
    for item in items {
        let action = item.kind == .worktree ? "git worktree remove" : item.kind == .simulator ? "simctl" : "delete"
        print("  \(Format.bytes(item.bytes).padding(toLength: 8, withPad: " ", startingAt: 0)) \(item.title) (\(action))")
    }
    guard confirmed else {
        print("\nNothing removed. Add --yes to do it.")
        return
    }
    let result = Janitor.clean(items)
    var remaining = report
    let removed = Set(result.outcomes.filter(\.succeeded).map(\.id))
    remaining.items.removeAll { removed.contains($0.id) }
    remaining.freeBytes = UInt64(max(0, Int64(report.freeBytes) + result.freedBytes))
    remaining.save()
    print("\nFreed \(Format.bytes(UInt64(max(0, result.freedBytes)))).")
    for failure in result.failures { print("  ✗ \(failure.title): \(failure.message ?? "failed")") }
    if !result.failures.isEmpty { exit(1) }
}

func ask(_ question: String) async {
    guard !question.isEmpty else {
        FileHandle.standardError.write(Data("usage: headroom ask QUESTION\n".utf8))
        exit(64)
    }
    guard let backend = DiagnosisService.backend() else {
        FileHandle.standardError.write(Data("\(DiagnosisError.noBackend.localizedDescription)\n".utf8))
        exit(1)
    }
    let monitor = Monitor()
    _ = await monitor.sample()
    try? await Task.sleep(for: .seconds(1))
    let snapshot = await monitor.sample()
    do {
        let answer = try await DiagnosisService.ask(question: question, conversation: [], history: History(),
                                                    snapshot: snapshot, disk: DiskReport.load(),
                                                    effort: DiagnosisSettings().askEffort, backend: backend)
        print(answer.answer)
        if !answer.followUps.isEmpty { print("\nYou could ask:\n" + answer.followUps.map { "  • \($0)" }.joined(separator: "\n")) }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

func history(hours: Double) {
    let since = Date().addingTimeInterval(-hours * 3_600)
    let history = History()
    let rows = history?.rows(since: since) ?? []
    guard let history, !rows.isEmpty else {
        print("No history yet. The menu bar app records one row a minute while it runs.")
        return
    }
    for line in AskPrompt.minutes(rows, .current) { print(line) }
    let moments = history.moments(since: since)
    let time = DateFormatter()
    time.dateFormat = "HH:mm"
    print(moments.isEmpty ? "\nNo slow moments." : "\nSlow moments:")
    for moment in moments {
        print("\(time.string(from: moment.start)) \(Format.minutes(moment.duration))\(moment.ongoing ? ", still slow" : "") · \(moment.reason ?? moment.cause)")
    }
}

func heat(days: Int) {
    let calendar = Calendar.current
    let history = History()
    let day = DateFormatter()
    day.locale = Locale(identifier: "en_GB")
    day.dateFormat = "EEE d MMM"
    var printed = false
    for offset in stride(from: max(1, days) - 1, through: 0, by: -1) {
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -offset, to: Date()) ?? Date())
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? Date()
        guard let heat = HeatDay(history?.rows(since: start, until: end) ?? []) else { continue }
        print("\(day.string(from: start).padding(toLength: 11, withPad: " ", startingAt: 0)) \(heat.line) · \(Format.minutes(Double(heat.minutes) * 60)) measured")
        printed = true
    }
    if !printed { print("No heat measured yet. The menu bar app records it once a minute while it runs.") }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "status":
    await status(json: arguments.contains("--json"))
case "explain":
    await explain(effort: option("--effort", in: arguments) ?? DiagnosisSettings().manualEffort)
case "set-key":
    let key = readLine(strippingNewline: true)?.trimmingCharacters(in: .whitespaces) ?? ""
    guard !key.isEmpty, APIKeyStore.save(key) else {
        FileHandle.standardError.write(Data("No key saved.\n".utf8))
        exit(1)
    }
    print("Saved. Headroom now uses the Claude API.")
case "delete-key":
    print(APIKeyStore.delete() ? "Removed." : "No key was stored.")
case "gate":
    await gate()
case "gate-pass":
    // By name, so that one word never starts every waiting build at once.
    let wanted = arguments.dropFirst().joined(separator: " ")
    let waiting = BuildGate.readState().waiting.filter { wanted == "--all" || (!wanted.isEmpty && $0.name.localizedCaseInsensitiveContains(wanted)) }
    for ticket in waiting { try? BuildGate.letThrough(ticket.id) }
    print(waiting.isEmpty ? "Nothing waiting matches. Give part of a project's name, or --all."
        : "Let \(waiting.count) through: " + waiting.map(\.name).joined(separator: ", "))
case "gate-status":
    await gateStatus()
case "mcp":
    await mcp()
case "disk":
    await disk(json: arguments.contains("--json"), cached: arguments.contains("--cached"), advise: arguments.contains("--advise"))
case "clean":
    clean(Array(arguments.dropFirst()))
case "ask":
    await ask(arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces))
case "heat":
    heat(days: option("--days", in: arguments).flatMap(Int.init) ?? 14)
case "history":
    history(hours: option("--hours", in: arguments).flatMap(Double.init) ?? 1)
case "measure":
    // Undocumented: what deleting a folder would free, for checking the scanner against du.
    for path in arguments.dropFirst() {
        let started = Date()
        let size = DiskUsage.measure((path as NSString).expandingTildeInPath)
        print("\(Format.bytes(size.allocated)) on disk, \(Format.bytes(size.reclaimable)) freed if deleted, "
            + "\(size.files) files, \(String(format: "%.2f", Date().timeIntervalSince(started))) s · \(path)")
    }
case "install-hook":
    do {
        // The hook outlives the gate's own wait so Claude Code never cuts it off first.
        let file = try HookInstaller.install(cli: cliPath(), timeout: HeadroomSettings.load().maxWaitSeconds + 60)
        print("Build gate hook installed in \(file.path). New Claude Code sessions will use it.")
    } catch {
        FileHandle.standardError.write(Data("Could not update settings: \(error)\n".utf8))
        exit(1)
    }
case "uninstall-hook":
    do {
        let file = try HookInstaller.uninstall()
        print("Build gate hook removed from \(file.path).")
    } catch {
        FileHandle.standardError.write(Data("Could not update settings: \(error)\n".utf8))
        exit(1)
    }
default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(arguments.isEmpty ? 0 : 64)
}
