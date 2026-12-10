import Foundation

/// Claude's read of a disk scan: what to remove now and why. Picks reference report items and are
/// validated against the report; nothing is removed until the user confirms.
public struct CleanupAdvice: Codable, Sendable, Equatable {
    public struct Pick: Codable, Sendable, Hashable {
        public var id: String
        public var why: String

        public init(id: String, why: String) {
            self.id = id
            self.why = why
        }
    }

    public var headline: String
    public var explanation: String
    public var picks: [Pick]
    public var cautions: [String]
    public var generatedAt: Date?
    public var backend: String?

    public init(headline: String, explanation: String, picks: [Pick], cautions: [String],
                generatedAt: Date? = nil, backend: String? = nil) {
        self.headline = headline
        self.explanation = explanation
        self.picks = picks
        self.cautions = cautions
        self.generatedAt = generatedAt
        self.backend = backend
    }

    public static let schema = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["headline", "explanation", "picks", "cautions"],
      "properties": {
        "headline": {"type": "string", "description": "One short sentence: how much can go and where it is."},
        "explanation": {"type": "string", "description": "At most 3 plain sentences, under 300 characters: where the space went and why it piles up."},
        "picks": {
          "type": "array",
          "description": "Items to remove now, by the exact ref given.",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["ref", "why"],
            "properties": {
              "ref": {"type": "string"},
              "why": {"type": "string", "description": "A few words, e.g. 'merged 3 weeks ago'."}
            }
          }
        },
        "cautions": {"type": "array", "items": {"type": "string"}, "description": "At most 3 short notes."}
      }
    }
    """

    /// Picks that name a real, removable item, in the order Claude gave them.
    public func validated(against report: DiskReport) -> [Pick] {
        var seen = Set<String>()
        return picks.filter { pick in
            guard let item = report.item(pick.id), item.safety != .keep, !seen.contains(pick.id) else { return false }
            seen.insert(pick.id)
            return true
        }
    }
}

enum CleanupPrompt {
    static let system = """
    You help a developer free disk space on their Mac. Headroom scanned the disk and lists what it could remove.
    Each item has a safety label set by rules that read git and the process table:
    - "safe": nothing is lost. Build output is rebuilt, caches download again, and a worktree is only listed when \
    its PR is merged or closed (or HEAD is already in the main branch) and it has no uncommitted changes. Removing a \
    worktree keeps its branch and commits.
    - "check": probably fine, and the reason says what would be lost.
    Items in use are not listed; their total is given as keptGB.

    Pick what to remove now. Get the disk comfortably above 15% free and give back space that is clearly dead, \
    without making the developer's day worse:
    - Prefer large safe items that have been idle longest. Finished worktrees first.
    - Build output used in the last few days costs a rebuild; skip it if there is enough elsewhere.
    - Include a "check" item only when its reason shows the loss is minor, and say what is lost in "why".
    - Use the exact refs given. Don't invent items.

    Write for the developer, plainly and exactly, in British spelling, without markdown or exclamation marks. The headline says how much can go. The explanation says \
    where the space went and why it piles up (for example, every agent worktree keeps its own build folder). \
    Cautions are short: what to know before deleting, or one habit that keeps this from coming back.
    """

    struct Payload: Encodable {
        struct Item: Encodable {
            var ref, kind, title, detail, safety, reason: String
            var gb: Double
            var idleDays: Int?
        }
        var diskFreeGB, diskTotalGB, safeGB, checkGB, keptGB: Double
        var checkoutsScanned: Int
        var items: [Item]
        var omittedItems: Int
    }

    /// Items get short refs ("i1", "i2"…) so no file paths leave the Mac. Returns the message and the ref map.
    static func userMessage(report: DiskReport, now: Date = Date(), limit: Int = 60) -> (text: String, refs: [String: String]) {
        let gb = 1_073_741_824.0
        func round(_ bytes: UInt64) -> Double { (Double(bytes) / gb * 10).rounded() / 10 }
        let candidates = report.items.filter { $0.safety != .keep }.sorted { $0.bytes > $1.bytes }
        var refs: [String: String] = [:]
        let items = candidates.prefix(limit).enumerated().map { index, item -> Payload.Item in
            let ref = "i\(index + 1)"
            refs[ref] = item.id
            return Payload.Item(ref: ref, kind: item.kind.rawValue, title: item.title, detail: item.detail,
                                safety: item.safety.rawValue, reason: item.reason, gb: round(item.bytes),
                                idleDays: item.lastUsed.map { Int(now.timeIntervalSince($0) / 86_400) })
        }
        let payload = Payload(diskFreeGB: round(report.freeBytes), diskTotalGB: round(report.totalBytes),
                              safeGB: round(report.bytes(.safe)), checkGB: round(report.bytes(.check)),
                              keptGB: round(report.bytes(.keep)), checkoutsScanned: report.checkouts, items: items,
                              omittedItems: max(0, candidates.count - limit))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = (try? encoder.encode(payload)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return ("Disk scan:\n\(json)", refs)
    }
}

extension DiagnosisService {
    public static func adviseCleanup(report: DiskReport, effort: String, backend: DiagnosisBackend) async throws -> CleanupAdvice {
        let message = CleanupPrompt.userMessage(report: report)
        let data = try await backend.complete(system: CleanupPrompt.system, user: message.text,
                                              schema: CleanupAdvice.schema, effort: effort)
        struct Raw: Decodable {
            struct Pick: Decodable { var ref: String; var why: String }
            var headline: String
            var explanation: String
            var picks: [Pick]
            var cautions: [String]
        }
        do {
            let raw = try JSONDecoder().decode(Raw.self, from: data)
            let picks = raw.picks.compactMap { pick in message.refs[pick.ref].map { CleanupAdvice.Pick(id: $0, why: pick.why) } }
            return CleanupAdvice(headline: raw.headline, explanation: raw.explanation, picks: picks,
                                 cautions: Array(raw.cautions.prefix(3)), generatedAt: Date(), backend: backend.name)
        } catch {
            throw DiagnosisError.badOutput(String(describing: error))
        }
    }
}
