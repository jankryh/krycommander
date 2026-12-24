import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct AIToolCall: Sendable, Equatable {
    public let id: String, name: String, arguments: String   // arguments = JSON object text
    public init(id: String, name: String, arguments: String) { self.id = id; self.name = name; self.arguments = arguments }
}

public enum AIMessage: Sendable, Equatable {
    case user(String)
    case assistant(text: String, calls: [AIToolCall])
    case toolResult(callID: String, content: String)
}

public struct AIToolSpec: Sendable, Equatable {
    public let name: String, description: String, schema: String   // schema = JSON text
}

/// The model's tools. Four read-only ones and `propose_changes`, which only *describes* changes (M4-AC-05).
public enum AIToolCatalog {
    public static let proposalName = "propose_changes"
    public static let readOnlyNames = ["list_directory", "glob", "grep", "read_file"]
    static let pathProp = #"{"type":"string","description":"Absolute path inside an approved root"}"#
    public static let all: [AIToolSpec] = [
        AIToolSpec(name: "list_directory", description: "List a folder (max 100 entries, each with an id usable in proposals).",
                   schema: #"{"type":"object","properties":{"path":\#(pathProp)},"required":["path"]}"#),
        AIToolSpec(name: "glob", description: "Find files by glob pattern (*, ?, **) below a folder (max 100 results).",
                   schema: #"{"type":"object","properties":{"path":\#(pathProp),"pattern":{"type":"string"}},"required":["path","pattern"]}"#),
        AIToolSpec(name: "grep", description: "Find text files below a folder that contain a literal, case-insensitive string (max 100 matches).",
                   schema: #"{"type":"object","properties":{"path":\#(pathProp),"text":{"type":"string"}},"required":["path","text"]}"#),
        AIToolSpec(name: "read_file", description: "Read one page (6000 characters) of a text or PDF file, by id or path.",
                   schema: #"{"type":"object","properties":{"file":{"type":"string","description":"File id or absolute path"},"page":{"type":"integer","minimum":1}},"required":["file"]}"#),
        AIToolSpec(name: proposalName,
                   description: "Propose at most 500 changes for the user to review: new_folder, move, rename, trash. Nothing runs until the user approves.",
                   schema: #"{"type":"object","properties":{"operations":{"type":"array","items":{"type":"object","properties":{"op":{"type":"string","enum":["new_folder","move","rename","trash"]},"ref":{"type":"string"},"parent":{"type":"string"},"name":{"type":"string"},"source":{"type":"string"},"to":{"type":"string"}},"required":["op"]}}},"required":["operations"]}"#),
    ]
}

public struct AIResponse: Sendable, Equatable {
    public let text: String
    public let toolCalls: [AIToolCall]
}

/// Nesting guard for untrusted JSON (provider bodies, tool arguments, proposals).
func jsonNestingExceeds(_ data: Data, _ limit: Int) -> Bool {
    var depth = 0, inString = false, escaped = false
    for b in data {
        if inString {
            if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }
        } else if b == 0x22 { inString = true }
        else if b == 0x5B || b == 0x7B { depth += 1; if depth > limit { return true } }
        else if b == 0x5D || b == 0x7D { depth -= 1 }
    }
    return false
}

private func jsonText(_ obj: Any) -> String {
    (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
}
private func jsonObject(_ text: String) -> Any { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? [String: Any]() }

/// M4-AC-02. Bodies are canonical JSON (sorted keys, no escaped slashes) so golden fixtures can be byte-compared.
public enum AIRequestBuilder {
    public static let anthropicVersion = "2023-06-01"

    public static func build(config: AIConfig, system: String, messages: [AIMessage], tools: [AIToolSpec] = AIToolCatalog.all,
                             apiKey: String, maxTokens: Int = 4096) throws(AIError) -> URLRequest {
        try config.validate()
        var base = config.provider.baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let anthropic: Bool
        if case .anthropic = config.provider { anthropic = true } else { anthropic = false }
        guard let url = URL(string: base + (anthropic ? "/v1/messages" : "/chat/completions")) else { throw .invalidBaseURL(base) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any]
        if anthropic {
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
            body = anthropicBody(config.provider.model, system, messages, tools, maxTokens)
        } else {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            body = openAIBody(config.provider.model, system, messages, tools, maxTokens)
        }
        req.httpBody = Data(jsonText(body).utf8)
        return req
    }

    private static func openAIBody(_ model: String, _ system: String, _ msgs: [AIMessage], _ tools: [AIToolSpec], _ max: Int) -> [String: Any] {
        var out: [[String: Any]] = [["role": "system", "content": system]]
        for m in msgs {
            switch m {
            case .user(let t): out.append(["role": "user", "content": t])
            case .assistant(let t, let calls):
                var d: [String: Any] = ["role": "assistant", "content": t.isEmpty && !calls.isEmpty ? NSNull() : t as Any]
                if !calls.isEmpty {
                    d["tool_calls"] = calls.map { ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any] }
                }
                out.append(d)
            case .toolResult(let id, let c): out.append(["role": "tool", "tool_call_id": id, "content": c])
            }
        }
        let specs = tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": jsonObject($0.schema)]] as [String: Any] }
        return ["model": model, "max_tokens": max, "messages": out, "tools": specs]
    }

    private static func anthropicBody(_ model: String, _ system: String, _ msgs: [AIMessage], _ tools: [AIToolSpec], _ max: Int) -> [String: Any] {
        var out: [[String: Any]] = [], pending: [[String: Any]] = []
        func flush() { if !pending.isEmpty { out.append(["role": "user", "content": pending]); pending = [] } }
        for m in msgs {
            switch m {
            case .toolResult(let id, let c): pending.append(["type": "tool_result", "tool_use_id": id, "content": c])
            case .user(let t): flush(); out.append(["role": "user", "content": t])
            case .assistant(let t, let calls):
                flush()
                var blocks: [[String: Any]] = t.isEmpty ? [] : [["type": "text", "text": t]]
                blocks += calls.map { ["type": "tool_use", "id": $0.id, "name": $0.name, "input": jsonObject($0.arguments)] as [String: Any] }
                out.append(["role": "assistant", "content": blocks])
            }
        }
        flush()
        let specs = tools.map { ["name": $0.name, "description": $0.description, "input_schema": jsonObject($0.schema)] as [String: Any] }
        return ["model": model, "max_tokens": max, "system": system, "messages": out, "tools": specs]
    }
}

/// M4-AC-03. Rejects bodies over 512 KiB, absurd nesting and unknown shapes.
public enum AIResponseParser {
    public static let maxBytes = 512 * 1024

    public static func parse(_ data: Data, status: Int, provider: AIProviderKind) throws(AIError) -> AIResponse {
        if data.count > maxBytes { throw .responseTooLarge }
        guard !jsonNestingExceeds(data, 64), let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw status / 100 == 2 ? .badResponse : .http(status)
        }
        if let e = root["error"] {
            let msg = ((e as? [String: Any])?["message"] as? String) ?? (e as? String) ?? "error"
            throw .provider(String(msg.prefix(300)))
        }
        guard status / 100 == 2 else { throw .http(status) }
        switch provider {
        case .openAICompatible: return try openAI(root)
        case .anthropic: return try anthropic(root)
        }
    }

    private static func openAI(_ root: [String: Any]) throws(AIError) -> AIResponse {
        guard let msg = ((root["choices"] as? [[String: Any]])?.first)?["message"] as? [String: Any] else { throw .badResponse }
        let text = (msg["content"] as? String) ?? ""
        var calls: [AIToolCall] = []
        for c in (msg["tool_calls"] as? [[String: Any]]) ?? [] {
            guard let id = c["id"] as? String, let f = c["function"] as? [String: Any],
                  let name = f["name"] as? String, let args = f["arguments"] as? String else { throw .badResponse }
            calls.append(AIToolCall(id: id, name: name, arguments: args))
        }
        if msg["content"] == nil && calls.isEmpty { throw .badResponse }
        return AIResponse(text: text, toolCalls: calls)
    }

    private static func anthropic(_ root: [String: Any]) throws(AIError) -> AIResponse {
        guard let blocks = root["content"] as? [[String: Any]] else { throw .badResponse }
        var text = "", calls: [AIToolCall] = []
        for b in blocks {
            switch b["type"] as? String {
            case "text": text += (b["text"] as? String) ?? ""
            case "tool_use":
                guard let id = b["id"] as? String, let name = b["name"] as? String, let input = b["input"] as? [String: Any] else { throw .badResponse }
                calls.append(AIToolCall(id: id, name: name, arguments: jsonText(input)))
            default: continue
            }
        }
        return AIResponse(text: text, toolCalls: calls)
    }
}

/// Transport seam: `URLSession` in the app, a stub in tests. No retries, no fallbacks (ADR 0005).
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    /// shortcut: the whole body is read before the 512 KiB check; upgrade to a streaming cap if providers misbehave.
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var r = request; r.timeoutInterval = 60
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil; cfg.urlCache = nil
        let session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: r)      // redirects are refused: the key never follows a redirect
        guard let http = resp as? HTTPURLResponse else { throw AIError.badResponse }
        return (data, http)
    }
}
