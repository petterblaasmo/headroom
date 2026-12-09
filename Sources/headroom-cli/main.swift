import Foundation
import HeadroomCore

let usage = """
usage: headroom <command>

  status [--json]   What is slowing the Mac down right now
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

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "status":
    await status(json: arguments.contains("--json"))
default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(arguments.isEmpty ? 0 : 64)
}
