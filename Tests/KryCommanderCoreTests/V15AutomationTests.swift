import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15AutomationTests {
    static let home = "/h/jan"
    static func parse(_ s: String) throws -> AutomationRequest { try AutomationURL.parse(s, home: home) }
    static func reason(_ s: String) -> String? {
        do { _ = try parse(s); return nil } catch let e as CoreError { if case .invalidAutomationURL(let r) = e { return r }; return "other:\(e)" } catch { return "x" }
    }

    @Test("V15-AC-31 open with a Czech path, ~/ and pane; reveal; command; scheme and action are case-insensitive")
    func valid() throws {
        #expect(try Self.parse("krycommander://open?path=%2FUsers%2Fjan%2FDokumenty%20%C4%8Desk%C3%A9&pane=right") == .open(path: "/Users/jan/Dokumenty české", pane: .right))
        #expect(try Self.parse("krycommander://open?path=~/Documents") == .open(path: "/h/jan/Documents", pane: nil))
        #expect(try Self.parse("krycommander://reveal?path=/tmp/a.txt&pane=left") == .reveal(path: "/tmp/a.txt", pane: .left))
        #expect(try Self.parse("krycommander://command?id=viewTree") == .command(id: "viewTree"))
        #expect(try Self.parse("KryCommander://OPEN?path=/tmp&pane=RIGHT") == .open(path: "/tmp", pane: .right))
    }

    @Test("V15-AC-32 every malformed or hostile URL is refused", arguments: [
        "http://open?path=/tmp", "krycommander://delete?path=/tmp", "krycommander://open", "krycommander://open?path=/tmp&x=1",
        "krycommander://open?path=/tmp&path=/etc", "krycommander://open?path=/tmp&pane=left&pane=left", "krycommander://user@open?path=/tmp",
        "krycommander://open:80?path=/tmp", "krycommander://open?path=/tmp#frag", "krycommander://open?path=docs/a", "krycommander://open?path=~user/x",
        "krycommander://open?path=/a/../b", "krycommander://open?path=/a/./b", "krycommander://open?path=%2e%2e%2fetc", "krycommander://open?path=/a%2F..",
        "krycommander://open?path=/a%2F%2e%2e%2Fb", "krycommander://open?path=/%252e%252e/etc", "krycommander://open?path=/a%2500b", "krycommander://open?path=/a%00b",
        "krycommander://open?path=/a%0Ab", "krycommander://open?path=/a%7Fb", "krycommander://open?path=sftp://h/x", "krycommander://open?path=file:///etc",
        "krycommander://open?path=/a/file%3A%2F%2F/b", "krycommander://open?path=%2Ffile%253A%252F%252Fx", "krycommander://open?path=/tmp&pane=middle",
        "krycommander://open?path=%ZZ", "krycommander://open?path=%FF", "krycommander://open?path=", "krycommander://open?path", "krycommander://reveal?id=viewTree",
        "krycommander://command", "krycommander://command?id=viewTree&path=/tmp", "krycommander://command?id=viewTree&pane=left", "krycommander://open?path=/tmp&id=x",
        "krycommander://open?path=/tmp\u{0}", "krycommander://open?path=/tmp\n", "krycommander://", "krycommander:/open?path=/tmp",
    ])
    func refused(_ url: String) {
        #expect(Self.reason(url) != nil, "\(url.debugDescription)")
    }

    @Test("V15-AC-32 overlong input: 4,096 bytes of path pass, one more is refused, and so is a huge raw URL")
    func overlong() throws {
        let ok = "/" + String(repeating: "a", count: AutomationURL.maxPathBytes - 1)
        _ = try Self.parse("krycommander://open?path=" + ok)
        #expect(Self.reason("krycommander://open?path=" + ok + "a") == "path too long")
        #expect(Self.reason("krycommander://open?path=/" + String(repeating: "%61", count: 20_000)) == "too long")
    }

    @Test("V15-AC-33 the whitelist exists in the registry; mutating, process-starting and user commands are refused")
    func whitelist() {
        for id in AutomationWhitelist.commands { #expect(CommandRegistry.byID(id) != nil, "\(id)") }
        #expect(Set(AutomationWhitelist.commands).count == AutomationWhitelist.commands.count)
        let reviewOrProcess = ["copy", "move", "rename", "multiRename", "sync", "newFolder", "clone", "trash", "zip", "openTerminal", "openVSCode", "openClaude", "openCodex",
                               "ask", "aiProposal", "undo", "connectServer", "checksum", "verifyChecksum", "settings", "edit", "splitFile", "joinFiles", "pbPaste", "pbMove", "open", "openWith", "save"]
        for id in reviewOrProcess { #expect(!AutomationWhitelist.commands.contains(id), "\(id)") }
        let userID = "user." + UUID().uuidString
        for id in ["trash", "copy", "ask", "undo", "splitFile", userID, "nope", ""] {
            #expect(throws: CoreError.automationNotAllowed(id)) { _ = try Self.parse("krycommander://command?id=" + id) }
        }
        #expect(throws: CoreError.automationNotAllowed("trash")) { _ = try AutomationResolver.resolve(.command(id: "trash"), facts: { _ in nil }) }
    }

    @Test("V15-AC-34 throttle: 5 per 2 s, the 6th dropped, allowed again after 2 s")
    func throttle() {
        var t = AutomationThrottle(); let t0 = Date(timeIntervalSince1970: 1000)
        for i in 0..<5 { let r = t.allow(at: t0.addingTimeInterval(Double(i) * 0.3)); #expect(r) }
        do { let r = t.allow(at: t0.addingTimeInterval(1.9)); #expect(!r) }
        do { let r = t.allow(at: t0.addingTimeInterval(2.0)); #expect(r, "the first one left the window") }
        do { let r = t.allow(at: t0.addingTimeInterval(2.1)); #expect(!r) }
        do { let r = t.allow(at: t0.addingTimeInterval(10)); #expect(r) }
    }

    @Test("V15-AC-34 resolver: open folder navigates, open file reveals, missing is not found, reveal of a folder opens its parent")
    func resolver() throws {
        let facts: (String) -> AutomationPathKind? = { ["/d": .directory, "/d/f.txt": .file, "/d/sub": .directory][$0] }
        #expect(try AutomationResolver.resolve(.open(path: "/d", pane: .left), facts: facts) == .navigate(folder: "/d", pane: .left))
        #expect(try AutomationResolver.resolve(.open(path: "/d/f.txt", pane: nil), facts: facts) == .reveal(folder: "/d", name: "f.txt", pane: nil))
        #expect(try AutomationResolver.resolve(.reveal(path: "/d/sub", pane: nil), facts: facts) == .reveal(folder: "/d", name: "sub", pane: nil))
        #expect(throws: CoreError.notFound("/d/zz")) { _ = try AutomationResolver.resolve(.open(path: "/d/zz", pane: nil), facts: facts) }
        #expect(throws: CoreError.notFound("/d/zz")) { _ = try AutomationResolver.resolve(.reveal(path: "/d/zz", pane: nil), facts: facts) }
        #expect(try AutomationResolver.resolve(.command(id: "viewTree"), facts: facts) == .command(id: "viewTree"))
    }
}
