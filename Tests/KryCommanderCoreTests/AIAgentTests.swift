import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import KryCommanderCore

@Suite struct AIAgentTests {
    static func setup() throws -> (TempDir, URL) {
        let t = try TempDir.make(["r/a.txt": .file("hello")])
        return (t, t.path("r").resolvingSymlinksInPath())
    }
    static let listCall = AIFix.oaCall("list_directory", "{\"path\":\"__ROOT__\"}")

    @Test("M4-AC-05 off by default: with AI disabled nothing is sent, not even a request is built")
    func off() async throws {
        let (keep, root) = try Self.setup(); defer { withExtendedLifetime(keep) {} }
        let stub = StubTransport([AIFix.oaText("x")])
        var c = AIFix.cfg(AIFix.openAI, roots: [root]); c.enabled = false
        #expect(await AIAgentLoop(isPlaceholder: { _ in false }, config: c, apiKey: AIFix.key, transport: stub).run(prompt: "hi") == .failed(.disabled))
        #expect(stub.requests.isEmpty)
        #expect(await AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: []), apiKey: AIFix.key, transport: stub).run(prompt: "hi") == .failed(.noRoots))
        #expect(await AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: "", transport: stub).run(prompt: "hi") == .failed(.noKey))
        let http = AIConfig(enabled: true, provider: .openAICompatible(baseURL: URL(string: "http://evil.example.com")!, model: "m"), approvedRoots: [root])
        if case .failed(.invalidBaseURL) = await AIAgentLoop(isPlaceholder: { _ in false }, config: http, apiKey: AIFix.key, transport: stub).run(prompt: "hi") {} else { Issue.record("http accepted") }
        #expect(stub.requests.isEmpty)
    }

    @Test("M4-AC-05 tool loop answers, reports file ids; the request carries only tool output from approved roots")
    func answer() async throws {
        let t = try TempDir.make(["r/a.txt": .file("hello"), "other/secret.txt": .file("TOPSECRET"), "r/.env": .file("ENVSECRET")])
        let root = t.path("r").resolvingSymlinksInPath()
        let list = AIFix.oaCall("list_directory", "{\"path\":\"\(root.path)\"}")
        let snoop = AIFix.oaCall("read_file", "{\"file\":\"\(t.path("other/secret.txt").path)\"}", id: "c2")
        let envr = AIFix.oaCall("read_file", "{\"file\":\"\(root.path)/.env\"}", id: "c3")
        let stub = StubTransport([list, snoop, envr, AIFix.oaText("placeholder")])
        let loop = AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: stub)
        let r = await loop.run(prompt: "what is here?")
        guard case .answer(let text, let files) = r else { Issue.record("\(r)"); return }
        #expect(text == "placeholder" && files.isEmpty)
        #expect(stub.requests.count == 4)
        let last = stub.bodies.last!
        #expect(last.contains("a.txt") && !last.contains("TOPSECRET") && !last.contains("ENVSECRET") && !last.contains(AIFix.key))
        for req in stub.requests { #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer \(AIFix.key)") }
        // an answer that mentions an id yields a clickable reference
        let loop2 = AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: StubTransport([]))
        let id = "\(loop2.toolbox.files.runID)-1"
        let stub2 = StubTransport([AIFix.oaCall("list_directory", "{\"path\":\"\(root.path)\"}"), AIFix.oaText("see \(id)")])
        let loop3 = AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: stub2, toolbox: loop2.toolbox)
        guard case .answer(_, let f2) = await loop3.run(prompt: "x") else { Issue.record("no answer"); return }
        #expect(f2.count == 1 && f2[0].url.lastPathComponent == "a.txt")       // .env is a credential path: never listed, never gets an id
    }

    @Test("M4-AC-05 anthropic shape works end to end through the same loop")
    func anthropic() async throws {
        let (keep, root) = try Self.setup(); defer { withExtendedLifetime(keep) {} }
        let call = AIFix.json(["content": [["type": "tool_use", "id": "t1", "name": "glob", "input": ["path": root.path, "pattern": "*.txt"]]]])
        let done = AIFix.json(["content": [["type": "text", "text": "found"]]])
        let stub = StubTransport([call, done])
        let r = await AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.anthropic, roots: [root]), apiKey: AIFix.key, transport: stub).run(prompt: "find")
        #expect(r == .answer(text: "found", files: []))
        #expect(stub.requests[0].value(forHTTPHeaderField: "x-api-key") == AIFix.key)
        #expect(stub.bodies[1].contains("tool_result"), "\(stub.bodies[1])")
        #expect(stub.bodies[1].contains("a.txt"))
    }

    @Test("M4-AC-05 max 10 model calls per segment, then .capped; continue() starts a new segment")
    func callCap() async throws {
        let (keep, root) = try Self.setup(); defer { withExtendedLifetime(keep) {} }
        let call = AIFix.oaCall("list_directory", "{\"path\":\"\(root.path)\"}")
        let stub = StubTransport(Array(repeating: call, count: 10) + [AIFix.oaText("late")])
        let loop = AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: stub)
        #expect(await loop.run(prompt: "loop") == .capped(reason: .calls))
        #expect(stub.requests.count == 10)
        #expect(await loop.continue() == .answer(text: "late", files: []))
        #expect(stub.requests.count == 11)
    }

    @Test("M4-AC-05 2-minute cap with an injected clock")
    func timeCap() async throws {
        let (keep, root) = try Self.setup(); defer { withExtendedLifetime(keep) {} }
        let clock = FakeClock(Date(timeIntervalSince1970: 0))
        final class Slow: HTTPTransport, @unchecked Sendable {
            let clock: FakeClock, call: Data; var n = 0
            init(_ c: FakeClock, _ d: Data) { clock = c; call = d }
            func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
                n += 1; clock.date = clock.date.addingTimeInterval(70)
                return (call, HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let slow = Slow(clock, AIFix.oaCall("list_directory", "{\"path\":\"\(root.path)\"}"))
        let loop = AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: slow, clock: clock)
        #expect(await loop.run(prompt: "x") == .capped(reason: .time))
        #expect(slow.n == 2)                    // 70 s + 70 s >= 120 s: no third call
    }

    @Test("M4-AC-05 context size cap stops the run")
    func contextCap() async throws {
        let big = String(repeating: "word ", count: 70_000)
        let (keep, root) = try Self.setup(); defer { withExtendedLifetime(keep) {} }
        let stub = StubTransport([AIFix.oaText("x")])
        let r = await AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: stub).run(prompt: big)
        #expect(r == .capped(reason: .context) && stub.requests.isEmpty)
    }

    @Test("M4-AC-05 cancellation stops the loop before the next call")
    func cancel() async throws {
        let (keep, root) = try Self.setup(); defer { withExtendedLifetime(keep) {} }
        let stub = StubTransport([AIFix.oaText("x")])
        let loop = AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: stub)
        let task = Task { () -> AIRunResult in
            while !Task.isCancelled { await Task.yield() }
            return await loop.run(prompt: "x")
        }
        task.cancel()
        #expect(await task.value == .cancelled && stub.requests.isEmpty)
    }

    @Test("M4-AC-05 the model gets no write tool; a made-up tool name is answered with an error and nothing runs")
    func noWriteTools() async throws {
        let names = AIToolCatalog.all.map(\.name)
        #expect(names == ["list_directory", "glob", "grep", "read_file", "propose_changes"])
        let (t, root) = try Self.setup()
        let stub = StubTransport([AIFix.oaCall("delete_file", "{\"path\":\"\(root.path)/a.txt\"}"), AIFix.oaCall("run_shell", "{\"cmd\":\"rm -rf /\"}", id: "c2"), AIFix.oaText("done")])
        _ = await AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key, transport: stub).run(prompt: "x")
        #expect(t.exists("r/a.txt") && stub.bodies[1].contains("unknown tool"))
    }

    @Test("M4-AC-05 propose_changes ends the run with the raw proposal; nothing is executed by the loop")
    func proposal() async throws {
        let (t, root) = try Self.setup()
        let args = "{\"operations\":[{\"op\":\"trash\",\"source\":\"zz-1\"}]}"
        let r = await AIAgentLoop(isPlaceholder: { _ in false }, config: AIFix.cfg(AIFix.openAI, roots: [root]), apiKey: AIFix.key,
                                  transport: StubTransport([AIFix.oaCall("propose_changes", args)])).run(prompt: "clean up")
        #expect(r == .proposal(raw: Data(args.utf8), text: ""))
        #expect(t.exists("r/a.txt"))
    }

    @Test("M4-AC-05 / security: the key never appears in errors, even when the server or transport echoes it")
    func keyRedaction() async throws {
        let (keep, root) = try Self.setup(); defer { withExtendedLifetime(keep) {} }
        let cfg = AIFix.cfg(AIFix.openAI, roots: [root])
        let echo = AIFix.json(["error": ["message": "Incorrect API key provided: \(AIFix.key)"]])
        let r1 = await AIAgentLoop(isPlaceholder: { _ in false }, config: cfg, apiKey: AIFix.key, transport: StubTransport([echo], status: 401)).run(prompt: "x")
        #expect(r1 == .failed(.provider("Incorrect API key provided: ***")))
        struct Boom: HTTPTransport {
            func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
                throw NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "failed for \(r.value(forHTTPHeaderField: "Authorization") ?? "")"])
            }
        }
        let r2 = await AIAgentLoop(isPlaceholder: { _ in false }, config: cfg, apiKey: AIFix.key, transport: Boom()).run(prompt: "x")
        if case .failed(let e) = r2 { #expect(!"\(e)".contains(AIFix.key) && !e.subject.contains(AIFix.key)) } else { Issue.record("\(r2)") }
        let r3 = await AIAgentLoop(isPlaceholder: { _ in false }, config: cfg, apiKey: AIFix.key, transport: StubTransport([Data("<html>".utf8)], status: 502)).run(prompt: "x")
        #expect(r3 == .failed(.http(502)))
        for k in AIError.allLocalizationKeys { #expect(!k.isEmpty) }
    }

    @Test("M4-AC-05 file references match whole ids: xxxx-1 is not found inside xxxx-10")
    func wholeTokenRefs() {
        #expect(!AIAgentLoop.mentions("see abcd-10.", "abcd-1") && AIAgentLoop.mentions("see abcd-1.", "abcd-1") && AIAgentLoop.mentions("abcd-10 and abcd-1", "abcd-1"))
    }
}
