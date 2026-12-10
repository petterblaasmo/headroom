import Foundation
import Security

public enum DiagnosisError: LocalizedError {
    case noBackend
    case http(Int, String)
    case refused(String)
    case truncated
    case badOutput(String)
    case process(String)

    public var errorDescription: String? {
        switch self {
        case .noBackend: "No way to reach Claude. Install Claude Code or run `headroom set-key`."
        case let .http(code, message): "Claude API error \(code): \(message)"
        case let .refused(category): "Claude declined to answer (\(category))."
        case .truncated: "Claude's answer was cut off."
        case let .badOutput(detail): "Could not read Claude's answer: \(detail)"
        case let .process(detail): "Claude Code failed: \(detail)"
        }
    }
}

public protocol DiagnosisBackend: Sendable {
    var name: String { get }
    /// Returns the JSON object Claude produced for `schema`.
    func complete(system: String, user: String, schema: String, effort: String) async throws -> Data
}

public struct DiagnosisSettings: Codable, Sendable {
    public var model = "claude-opus-5-5"
    /// Low effort keeps automatic diagnoses fast and cheap; the Explain button asks for more.
    public var autoEffort = "low"
    public var manualEffort = "medium"
    /// Questions in the Ask box should answer in seconds.
    public var askEffort = "low"

    public init() {}
}

public enum DiagnosisService {
    /// The Messages API when a key is configured, otherwise the user's own Claude Code login.
    public static func backend(settings: DiagnosisSettings = DiagnosisSettings()) -> DiagnosisBackend? {
        if let key = APIKeyStore.load() {
            return MessagesAPIBackend(apiKey: key, model: settings.model)
        }
        if let claude = ClaudeCodeBackend.locate() {
            return ClaudeCodeBackend(executable: claude.executable, configDir: claude.configDir, model: settings.model)
        }
        return nil
    }

    public static func diagnose(snapshot: Snapshot, trend: TrendSummary?, paused: Set<String>, disk: DiskReport? = nil,
                                effort: String, backend: DiagnosisBackend) async throws -> Diagnosis {
        let user = DiagnosisPrompt.userMessage(snapshot: snapshot, trend: trend, paused: paused, disk: disk)
        let data = try await backend.complete(system: DiagnosisPrompt.system, user: user, schema: Diagnosis.schema, effort: effort)
        do {
            var diagnosis = try JSONDecoder().decode(Diagnosis.self, from: data)
            diagnosis.generatedAt = Date()
            diagnosis.backend = backend.name
            return diagnosis
        } catch {
            throw DiagnosisError.badOutput(String(describing: error))
        }
    }
}

// MARK: - Messages API

public struct MessagesAPIBackend: DiagnosisBackend {
    let apiKey: String
    let model: String
    public var name: String { "Claude API (\(model))" }

    public func complete(system: String, user: String, schema: String, effort: String) async throws -> Data {
        guard let schemaObject = try? JSONSerialization.jsonObject(with: Data(schema.utf8)) else {
            throw DiagnosisError.badOutput("invalid schema")
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16_000,
            "system": system,
            "messages": [["role": "user", "content": user]],
            "output_config": ["effort": effort, "format": ["type": "json_schema", "schema": schemaObject]],
            // If a safety classifier declines, let the API retry on its default fallback model.
            "fallbacks": "default",
        ]
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw DiagnosisError.http(status, message)
        }
        switch json["stop_reason"] as? String {
        case "refusal":
            let category = (json["stop_details"] as? [String: Any])?["category"] as? String ?? "unknown"
            throw DiagnosisError.refused(category)
        case "max_tokens":
            throw DiagnosisError.truncated
        default:
            break
        }
        let text = (json["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard !text.isEmpty else { throw DiagnosisError.badOutput("empty response") }
        return Data(text.utf8)
    }
}

/// The API key lives in the login keychain, never in a file.
public enum APIKeyStore {
    static let service = "Headroom"
    static let account = "anthropic-api-key"

    public static func load() -> String? {
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return env }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    @discardableResult
    public static func save(_ key: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var attributes = base
        attributes[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public static func delete() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }
}

// MARK: - Claude Code

/// Runs `claude -p` with no tools, no MCP servers and no settings, so it only answers the question.
/// It signs in with the user's existing Claude Code login, so no API key is needed.
public struct ClaudeCodeBackend: DiagnosisBackend {
    let executable: String
    let configDir: String?
    let model: String
    public var name: String { "Claude Code (\(model))" }

    public static func locate() -> (executable: String, configDir: String?)? {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [environment["HEADROOM_CLAUDE"], "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude",
                          "/usr/local/bin/claude", "\(home)/.claude/local/claude"].compactMap { $0 }
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        return (executable, environment["CLAUDE_CONFIG_DIR"] ?? shellConfigDir())
    }

    /// Apps launched from Finder don't inherit shell variables, so ask the user's shell once.
    private static func shellConfigDir() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard let output = try? run(shell, ["-ilc", "printf '\\n__HR__%s' \"$CLAUDE_CONFIG_DIR\""], timeout: 10) else { return nil }
        guard let marker = output.range(of: "__HR__", options: .backwards) else { return nil }
        let value = output[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    public func complete(system: String, user: String, schema: String, effort: String) async throws -> Data {
        let arguments = [
            "-p", "--model", model, "--effort", effort, "--output-format", "json", "--json-schema", schema,
            "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence",
            "--disable-slash-commands", "--system-prompt", system, user,
        ]
        var environment = ProcessInfo.processInfo.environment
        if let configDir { environment["CLAUDE_CONFIG_DIR"] = configDir }
        let executable = self.executable
        let output = try await Task.detached {
            try Self.run(executable, arguments, environment: environment, timeout: 180,
                         directory: FileManager.default.temporaryDirectory)
        }.value
        guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any] else {
            throw DiagnosisError.process(String(output.suffix(300)))
        }
        if json["is_error"] as? Bool == true {
            throw DiagnosisError.process(json["result"] as? String ?? "unknown error")
        }
        if let structured = json["structured_output"], JSONSerialization.isValidJSONObject(structured) {
            return try JSONSerialization.data(withJSONObject: structured)
        }
        if let result = json["result"] as? String { return Data(result.utf8) }
        throw DiagnosisError.badOutput("no structured output")
    }

    static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                    timeout: TimeInterval, directory: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = DispatchTime.now() + timeout
        DispatchQueue.global().asyncAfter(deadline: deadline) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit else { throw DiagnosisError.process("timed out") }
        return String(decoding: data, as: UTF8.self)
    }
}
