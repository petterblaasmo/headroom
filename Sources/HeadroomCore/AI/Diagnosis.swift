import Foundation

/// What Claude says about a snapshot. Actions reference causes by id and are validated against the
/// snapshot before the UI offers them; the model never runs anything itself.
public struct Diagnosis: Codable, Sendable, Equatable {
    public var headline: String
    public var explanation: String
    public var actions: [DiagnosisAction]
    public var prevention: [String]
    public var generatedAt: Date?
    public var backend: String?

    public init(headline: String, explanation: String, actions: [DiagnosisAction], prevention: [String],
                generatedAt: Date? = nil, backend: String? = nil) {
        self.headline = headline
        self.explanation = explanation
        self.actions = actions
        self.prevention = prevention
        self.generatedAt = generatedAt
        self.backend = backend
    }
}

public struct DiagnosisAction: Codable, Sendable, Equatable {
    public var kind: String
    /// Empty when the action does not target a cause.
    public var causeID: String
    /// 0 when the action does not target a single process.
    public var pid: Int
    public var label: String
    public var why: String

    public init(kind: String, causeID: String, pid: Int, label: String, why: String) {
        self.kind = kind
        self.causeID = causeID
        self.pid = pid
        self.label = label
        self.why = why
    }
}

extension Diagnosis {
    /// JSON Schema for structured output. Every property is required; "no value" is "" or 0.
    public static let schema: String = """
    {"type":"object","additionalProperties":false,"required":["headline","explanation","actions","prevention"],
     "properties":{
      "headline":{"type":"string","description":"One plain sentence naming the main cause, under 90 characters."},
      "explanation":{"type":"string","description":"At most 3 short sentences, under 300 characters: what is happening, why it makes the Mac slow, and how sure you are."},
      "actions":{"type":"array","maxItems":4,"items":{"type":"object","additionalProperties":false,
        "required":["kind","causeID","pid","label","why"],
        "properties":{
          "kind":{"type":"string","enum":["pause","resume","terminate","quitApp","killProcess","revealInFinder"]},
          "causeID":{"type":"string","description":"An id from causes[], or empty."},
          "pid":{"type":"integer","description":"A pid for killProcess, else 0."},
          "label":{"type":"string","description":"Button text, under 32 characters."},
          "why":{"type":"string","description":"One short sentence."}}}},
      "prevention":{"type":"array","maxItems":3,"items":{"type":"string"},
        "description":"Concrete changes that stop this from happening again, each one short sentence under 100 characters."}}}
    """

    /// The causes this diagnosis acts on that exist in `snapshot`. Once one of them quits, ends or finishes,
    /// the diagnosis describes a Mac that is gone.
    public func targets(in snapshot: Snapshot) -> Set<String> {
        Set(validated(against: snapshot).compactMap(\.causeID))
    }

    /// Keeps only actions that point at something real and safe in `snapshot`.
    public func validated(against snapshot: Snapshot) -> [SuggestedAction] {
        let hosts = Set(snapshot.agentHostIDs)
        return actions.compactMap { action in
            guard let kind = ActionKind(rawValue: action.kind),
                  let cause = snapshot.cause(action.causeID), cause.isControllable else { return nil }
            switch kind {
            case .quitApp:
                guard cause.kind == .app, !hosts.contains(cause.id) else { return nil }
            case .terminate:
                guard !hosts.contains(cause.id) else { return nil }
            case .killProcess:
                guard action.pid > 0, cause.pids.contains(Int32(action.pid)) else { return nil }
            case .revealInFinder:
                guard cause.repo != nil || cause.appPath != nil else { return nil }
            case .pause, .resume:
                guard !hosts.contains(cause.id) else { return nil }
            }
            return SuggestedAction(kind: kind, causeID: cause.id, pid: kind == .killProcess ? Int32(action.pid) : nil,
                                   label: String(action.label.prefix(40)))
        }
    }
}
