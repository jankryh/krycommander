import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import KryCommanderCore

/// Scripted transport: no network. Records every request it is asked to send.
final class StubTransport: HTTPTransport, @unchecked Sendable {   // test double guarded by a lock
    private let lock = NSLock()
    private var queue: [Data], sent: [URLRequest] = []
    let status: Int
    init(_ responses: [Data], status: Int = 200) { queue = responses; self.status = status }
    var requests: [URLRequest] { lock.withLock { sent } }
    var bodies: [String] { requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) } }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let d: Data = lock.withLock { sent.append(request); return queue.isEmpty ? Data("{}".utf8) : queue.removeFirst() }
        return (d, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

enum AIFix {
    static let key = "sk-test-SECRET-KEY-123"
    static let openAI = AIConfig(enabled: true, provider: .openAICompatible(baseURL: URL(string: "https://api.example.com/v1")!, model: "m1"))
    static let anthropic = AIConfig(enabled: true, provider: .anthropic(baseURL: URL(string: "https://api.example.com")!, model: "c1"))
    static func cfg(_ base: AIConfig, roots: [URL]) -> AIConfig { var c = base; c.approvedRoots = roots; return c }

    static func fixture(_ name: String) throws -> String {
        let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/ai/\(name)")
        return try String(contentsOf: u, encoding: .utf8)
    }
    static func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    static func oaText(_ t: String) -> Data { json(["choices": [["message": ["role": "assistant", "content": t]]]]) }
    static func oaCall(_ name: String, _ args: String, id: String = "c1") -> Data {
        json(["choices": [["message": ["role": "assistant", "content": NSNull(),
                                       "tool_calls": [["id": id, "type": "function", "function": ["name": name, "arguments": args]]]]]]])
    }
    static func esc(_ s: String) -> String { String(String(data: json([s]), encoding: .utf8)!.dropFirst().dropLast()) }
}

@Suite struct AIConfigProviderTests {
    @Test("M4-AC-01 off by default; https only except localhost/127.0.0.1; Codable form has no key")
    func config() throws {
        #expect(AIConfig().enabled == false)
        #expect(throws: AIError.disabled) { try AIConfig().requireReady() }
        for ok in ["https://api.example.com/v1", "http://localhost:11434/v1", "http://127.0.0.1:8080", "HTTPS://x.io"] {
            try AIConfig.checkBaseURL(URL(string: ok)!)
        }
        for bad in ["http://api.example.com/v1", "http://localhost.evil.com", "http://127.0.0.1.evil.com", "ftp://localhost",
                    ["https://user", ":", "pw", "@api.example.com"].joined(), "http://evil.com/localhost", "file:///etc/passwd", "https:///nohost"] {
            #expect(throws: AIError.self, "\(bad)") { try AIConfig.checkBaseURL(URL(string: bad)!) }
        }
        var c = AIFix.openAI; c.approvedRoots = []
        #expect(throws: AIError.noRoots) { try c.requireReady() }
        let enc = String(decoding: try JSONEncoder().encode(AIFix.cfg(AIFix.anthropic, roots: [URL(fileURLWithPath: "/tmp")])), as: UTF8.self)
        #expect(!enc.lowercased().contains("key") && !enc.contains("secret") && !enc.contains("token"))
        #expect(try JSONDecoder().decode(AIConfig.self, from: JSONEncoder().encode(AIFix.anthropic)) == AIFix.anthropic)
    }

    static let history: [AIMessage] = [
        .user("find invoices"),
        .assistant(text: "", calls: [AIToolCall(id: "c1", name: "list_directory", arguments: #"{"path":"/r/docs"}"#)]),
        .toolResult(callID: "c1", content: "a1-1\tfile\t12\t/r/docs/a.txt"),
    ]

    @Test("M4-AC-02 request bodies are byte-equal to the golden fixtures; headers per provider")
    func golden() throws {
        let o = try AIRequestBuilder.build(config: AIFix.openAI, system: "SYS", messages: Self.history, apiKey: AIFix.key)
        #expect(o.url?.absoluteString == "https://api.example.com/v1/chat/completions" && o.httpMethod == "POST")
        #expect(o.value(forHTTPHeaderField: "Authorization") == "Bearer \(AIFix.key)")
        #expect(o.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(String(decoding: o.httpBody!, as: UTF8.self) == (try AIFix.fixture("openai-request.json")).trimmingCharacters(in: .newlines))
        let a = try AIRequestBuilder.build(config: AIFix.anthropic, system: "SYS", messages: Self.history, apiKey: AIFix.key)
        #expect(a.url?.absoluteString == "https://api.example.com/v1/messages")
        #expect(a.value(forHTTPHeaderField: "x-api-key") == AIFix.key && a.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(a.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(String(decoding: a.httpBody!, as: UTF8.self) == (try AIFix.fixture("anthropic-request.json")).trimmingCharacters(in: .newlines))
        // the key is a header only, never part of a body
        #expect(!String(decoding: o.httpBody!, as: UTF8.self).contains(AIFix.key) && !String(decoding: a.httpBody!, as: UTF8.self).contains(AIFix.key))
    }

    @Test("M4-AC-02 a trailing slash in the base URL does not double up")
    func slash() throws {
        let c = AIConfig(enabled: true, provider: .openAICompatible(baseURL: URL(string: "https://h.io/v1/")!, model: "m"), approvedRoots: [])
        #expect(try AIRequestBuilder.build(config: c, system: "s", messages: [.user("x")], apiKey: "k").url?.absoluteString == "https://h.io/v1/chat/completions")
    }

    @Test("M4-AC-03 parser: text, tool calls (OpenAI + Anthropic), provider errors, size and shape limits")
    func parser() throws {
        let oa = AIFix.openAI.provider, an = AIFix.anthropic.provider
        #expect(try AIResponseParser.parse(AIFix.oaText("hi"), status: 200, provider: oa) == AIResponse(text: "hi", toolCalls: []))
        let r = try AIResponseParser.parse(AIFix.oaCall("glob", #"{"path":"/r"}"#), status: 200, provider: oa)
        #expect(r.toolCalls == [AIToolCall(id: "c1", name: "glob", arguments: #"{"path":"/r"}"#)] && r.text == "")
        let ant = AIFix.json(["content": [["type": "text", "text": "ok "], ["type": "tool_use", "id": "t1", "name": "grep", "input": ["path": "/r", "text": "x"]]]])
        let p = try AIResponseParser.parse(ant, status: 200, provider: an)
        #expect(p.text == "ok " && p.toolCalls.count == 1 && p.toolCalls[0].id == "t1" && p.toolCalls[0].arguments == #"{"path":"\/r","text":"x"}"#.replacingOccurrences(of: "\\/", with: "/"))
        #expect(throws: AIError.provider("bad key")) { try AIResponseParser.parse(AIFix.json(["error": ["message": "bad key"]]), status: 401, provider: oa) }
        #expect(throws: AIError.http(500)) { try AIResponseParser.parse(Data("<html>".utf8), status: 500, provider: oa) }
        #expect(throws: AIError.http(429)) { try AIResponseParser.parse(AIFix.json(["x": 1]), status: 429, provider: oa) }
        #expect(throws: AIError.badResponse) { try AIResponseParser.parse(AIFix.json(["x": 1]), status: 200, provider: oa) }
        #expect(throws: AIError.badResponse) { try AIResponseParser.parse(AIFix.json(["choices": []]), status: 200, provider: oa) }
        #expect(throws: AIError.badResponse) { try AIResponseParser.parse(AIFix.json(["content": "str"]), status: 200, provider: an) }
        #expect(throws: AIError.badResponse) { try AIResponseParser.parse(AIFix.json(["choices": [["message": ["tool_calls": [["id": 1]]]]]]), status: 200, provider: oa) }
        #expect(throws: AIError.badResponse) { try AIResponseParser.parse(Data(String(repeating: "[", count: 100_000).utf8), status: 200, provider: oa) }
        let big = Data(("{\"choices\":[{\"message\":{\"content\":\"" + String(repeating: "a", count: AIResponseParser.maxBytes) + "\"}}]}").utf8)
        #expect(throws: AIError.responseTooLarge) { try AIResponseParser.parse(big, status: 200, provider: oa) }
    }
}
