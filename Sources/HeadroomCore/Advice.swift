import Foundation

/// One thing worth doing to get memory back, and what it gives.
public struct Suggestion: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Shut down a simulator nobody uses.
        case simulator
        /// End dev servers nothing is connected to.
        case servers
        /// Close test browsers nothing happens in any more.
        case browsers
        /// Restart an app that has grown large over days.
        case app
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var line: String
    public var bytes: UInt64
    /// The causes or workloads it is about.
    public var subjects: [String]

    /// Whether doing it gives all of `bytes` back. A restarted app takes some of it again.
    public var freesAll: Bool { kind != .app }
}

extension Snapshot {
    /// An app this large, as a share of the Mac's memory, is worth restarting once it has been open for hours:
    /// what it holds by then is mostly what it has gathered, not what it needs.
    public static let largeAppShare = 0.15
    public static let largeAppAge: TimeInterval = 6 * 3_600

    /// What is worth doing right now, the surest and biggest first: what gives all its memory back comes
    /// before a restart, which gives back only what the app had gathered.
    public func suggestions(limit: Int = 3) -> [Suggestion] {
        var sure = unusedSimulators().map {
            Suggestion(id: $0.id, kind: .simulator, title: $0.title, line: $0.simulatorLine, bytes: $0.footprint, subjects: [$0.id])
        }
        let idle = workloads.filter { !$0.leftoverIDs.isEmpty }
        if let first = idle.first {
            let quiet = Format.minutes(idle.map(\.quietFor).min() ?? 0)
            let bytes = idle.flatMap(\.leftoverIDs).reduce(UInt64(0)) { $0 + (cause($1)?.footprint ?? 0) }
            sure.append(Suggestion(id: "servers", kind: .servers,
                                   title: idle.count == 1 ? "Idle dev server" : "\(idle.count) idle dev servers",
                                   line: idle.count == 1 ? "Unused for \(quiet) · \(first.title)" : "Nothing connected for \(quiet)",
                                   bytes: bytes, subjects: idle.map(\.id)))
        }
        let browsers = unusedBrowsers()
        if !browsers.isEmpty {
            sure.append(Suggestion(id: "browsers", kind: .browsers,
                                   title: browsers.count == 1 ? "Unused test browser" : "\(browsers.count) unused test browsers",
                                   line: "Nothing done \(browsers.count == 1 ? "in it" : "in them") for \(Format.minutes(browsers.map(\.quietFor).min() ?? 0))",
                                   bytes: browsers.reduce(0) { $0 + $1.footprint }, subjects: browsers.map(\.id)))
        }
        let large = UInt64(Double(system.physicalMemory) * Self.largeAppShare)
        let apps = causes.filter {
            $0.kind == .app && $0.footprint >= large && $0.age >= Self.largeAppAge && !agentHostIDs.contains($0.id)
        }.map {
            Suggestion(id: $0.id, kind: .app, title: $0.title, line: "Open for \(Format.duration($0.age)) · a restart starts it fresh",
                       bytes: $0.footprint, subjects: [$0.id])
        }
        func heaviest(_ one: Suggestion, _ other: Suggestion) -> Bool { (one.bytes, one.id) > (other.bytes, other.id) }
        return Array((sure.sorted(by: heaviest) + apps.sorted(by: heaviest)).prefix(limit))
    }
}
