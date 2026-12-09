import Foundation
import HeadroomCore

let usage = """
usage: headroom <command>

  status [--json]          What is slowing the Mac down right now
  explain [--effort LEVEL] Ask Claude why, and what to do (default effort: medium)
  set-key                  Store an Anthropic API key in the keychain (reads stdin)
  delete-key               Remove the stored key (Headroom then uses Claude Code)
"""

func printStatus(_ snapshot: Snapshot) {
    let s = snapshot.system
    print("Headroom: \(snapshot.severity.label.uppercased())")
    print("Memory  \(Format.bytes(s.usedMemory)) of \(Format.bytes(s.physicalMemory)) used · pressure \(s.pressure.rawValue) · "
        + "swap \(Format.bytes(s.swapUsed)) of \(Format.bytes(s.swapTotal)) (\(Format.rate(s.swapPerSec)))")
    print("CPU     \(Format.percent(s.cpuUser)) user · \(Format.percent(s.cpuSystem)) kernel · load \(String(format: "%.0f", s.loadAverage)) on \(s.cores) cores")
    print("Disk    \(Format.bytes(s.diskFree)) free of \(Format.bytes(s.diskTotal)) · I/O \(Format.rate(s.diskReadPerSec + s.diskWritePerSec)) · "
        + "\(Format.bytes(UInt64(s.writtenPerDay)))/day written since boot")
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
        printStatus(snapshot)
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
                                                            effort: effort, backend: backend)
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

func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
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
default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(arguments.isEmpty ? 0 : 64)
}
