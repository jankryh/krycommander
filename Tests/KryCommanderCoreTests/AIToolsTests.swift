import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct AIToolsTests {
    /// root/{docs/{a.txt,b.md,sub/c.txt},.ssh/id_rsa,.env,secret.pem,notes.key,Library/Keychains/x}, outside/{o.txt}, root/link -> outside
    static func world() throws -> (TempDir, root: URL, outside: URL) {
        let t = try TempDir.make([
            "root/docs/a.txt": .file("alpha invoice 2024"), "root/docs/b.md": .file("# beta"), "root/docs/sub/c.txt": .file("gamma INVOICE"),
            "root/.ssh/id_rsa": .file("PRIVATE"), "root/.env": .file("TOKEN=1"), "root/secret.pem": .file("pem"),
            "root/notes.key": .file("k"), "root/Library/Keychains/x": .file("kc"), "root/id_rsa.pub": .file("pub"), "root/.netrc": .file("n"),
            "root/.gnupg/pubring": .file("g"), "root/.envrc": .file("e"),
            "outside/o.txt": .file("outside data"),
        ])
        try FileManager.default.createSymbolicLink(atPath: t.path("root/link").path, withDestinationPath: t.path("outside").path)
        try FileManager.default.createSymbolicLink(atPath: t.path("root/docs/filelink").path, withDestinationPath: t.path("outside/o.txt").path)
        return (t, t.path("root").resolvingSymlinksInPath(), t.path("outside").resolvingSymlinksInPath())
    }
    static func args(_ d: [String: Any]) -> String { String(decoding: AIFix.json(d), as: UTF8.self) }

    @Test("M4-AC-04 list/glob/grep/read work inside the root and hand out run-scoped ids")
    func happy() throws {
        let (t, root, _) = try Self.world(); _ = t
        let tb = AIToolbox(isPlaceholder: { _ in false }, roots: [root])
        let list = tb.call(name: "list_directory", arguments: Self.args(["path": root.appendingPathComponent("docs").path]))
        #expect(list.contains("a.txt") && list.contains("b.md") && list.contains("sub") && !list.contains("filelink"))
        #expect(list.contains("\(tb.files.runID)-1"))
        let g = tb.call(name: "glob", arguments: Self.args(["path": root.path, "pattern": "*.txt"]))
        #expect(g.contains("a.txt") && g.contains("c.txt") && !g.contains("b.md"))
        #expect(tb.call(name: "glob", arguments: Self.args(["path": root.path, "pattern": "docs/*.txt"])).contains("a.txt"))
        #expect(!tb.call(name: "glob", arguments: Self.args(["path": root.path, "pattern": "docs/*.txt"])).contains("c.txt"))
        let gr = tb.call(name: "grep", arguments: Self.args(["path": root.path, "text": "invoice"]))
        #expect(gr.contains("a.txt") && gr.contains("c.txt") && !gr.contains("b.md"))
        let id = try #require(tb.files.all.first { $0.entry.url.lastPathComponent == "a.txt" }?.id)
        #expect(tb.call(name: "read_file", arguments: Self.args(["file": id])).contains("alpha invoice 2024"))
        #expect(tb.call(name: "read_file", arguments: Self.args(["file": root.appendingPathComponent("docs/b.md").path])).contains("# beta"))
    }

    @Test("M4-AC-04 outside roots, .. traversal, relative paths and symlinks resolving outside are refused")
    func confinement() throws {
        let (t, root, outside) = try Self.world(); _ = t
        let tb = AIToolbox(isPlaceholder: { _ in false }, roots: [root])
        for p in [outside.path, root.path + "/../outside", root.path + "/docs/../../outside/o.txt", "docs", "", root.path + "/link",
                  root.path + "/link/o.txt", root.path + "/docs/filelink", "/etc", "/"] {
            for tool in ["list_directory", "glob", "grep"] {
                let r = tb.call(name: tool, arguments: Self.args(["path": p, "pattern": "*", "text": "x"]))
                #expect(r.hasPrefix("error"), "\(tool) \(p) -> \(r)")
            }
            #expect(tb.call(name: "read_file", arguments: Self.args(["file": p])).hasPrefix("error"), "read \(p)")
        }
        #expect(!tb.call(name: "grep", arguments: Self.args(["path": root.path, "text": "outside data"])).contains("o.txt"))   // links are never walked
        #expect(!tb.call(name: "glob", arguments: Self.args(["path": root.path, "pattern": "**"])).contains("o.txt"))
        #expect(tb.call(name: "read_file", arguments: Self.args(["file": "zzz-99"])).hasPrefix("error"))                   // unknown id
        #expect(AIToolbox(isPlaceholder: { _ in false }, roots: [root]).call(name: "read_file", arguments: Self.args(["file": "\(tb.files.runID)-1"])).hasPrefix("error"))
    }

    @Test("M4-AC-04 credential paths are excluded from listing, search, read and the id table")
    func credentials() throws {
        let (t, root, _) = try Self.world(); _ = t
        let tb = AIToolbox(isPlaceholder: { _ in false }, roots: [root])
        let all = tb.call(name: "list_directory", arguments: Self.args(["path": root.path]))
            + tb.call(name: "glob", arguments: Self.args(["path": root.path, "pattern": "**"]))
            + tb.call(name: "grep", arguments: Self.args(["path": root.path, "text": "e"]))
        for secret in [".ssh", "id_rsa", ".env", "secret.pem", "notes.key", "Keychains", ".netrc", ".gnupg", ".envrc"] {
            #expect(!all.contains(secret) || secret == "id_rsa" && all.contains("id_rsa.pub") == false, "leaked \(secret)")
        }
        #expect(!all.contains("PRIVATE") && !all.contains("TOKEN"))
        for p in [".ssh/id_rsa", ".env", "secret.pem", "notes.key", "Library/Keychains/x", ".netrc", ".gnupg/pubring", "id_rsa.pub"] {
            #expect(tb.call(name: "read_file", arguments: Self.args(["file": root.appendingPathComponent(p).path])).hasPrefix("error"), "\(p)")
        }
        for p in [".ssh", ".gnupg", "Library/Keychains"] {
            #expect(tb.call(name: "list_directory", arguments: Self.args(["path": root.appendingPathComponent(p).path])).hasPrefix("error"), "\(p)")
        }
        #expect(!tb.files.all.contains { ApprovedRoots.isCredential($0.entry.url.path) })
        // a root that is itself a credential folder grants nothing
        #expect(AIToolbox(isPlaceholder: { _ in false }, roots: [root.appendingPathComponent(".ssh")]).call(name: "list_directory", arguments: Self.args(["path": root.appendingPathComponent(".ssh").path])).hasPrefix("error"))
        for c in ["/h/.ssh/x", "/h/.gnupg", "/h/Library/Keychains/login.keychain-db", "/h/.env", "/h/.env.local", "/h/a.pem", "/h/b.key", "/h/id_rsa", "/h/id_rsa.pub", "/h/.netrc", "/h/.AWS/credentials"] {
            #expect(ApprovedRoots.isCredential(c), "\(c)")
        }
        for c in ["/h/docs/a.txt", "/h/keynote.pdf", "/h/environment.txt", "/h/Library/Preferences/x", "/h/monkey/ssh"] { #expect(!ApprovedRoots.isCredential(c), "\(c)") }
    }

    @Test("M4-AC-04 limits: 100 results, 100,000 examined, 6,000 chars per page, 32 MiB; binary and bad args refused")
    func limits() throws {
        let t = try TempDir.make(["r/big.txt": .file(String(repeating: "x", count: 14_000)), "r/huge.txt": .file("h")])
        for i in 0..<130 { try t.add("r/many/f\(i).txt", .file("hit")) }
        let root = t.path("r").resolvingSymlinksInPath()
        let tb = AIToolbox(isPlaceholder: { _ in false }, roots: [root])
        let many = root.appendingPathComponent("many").path
        let list = tb.call(name: "list_directory", arguments: AIToolsTests.args(["path": many]))
        #expect(list.split(separator: "\n").count == 101 && list.contains("truncated: 30"))
        let g = tb.call(name: "glob", arguments: AIToolsTests.args(["path": many, "pattern": "*.txt"]))
        #expect(g.split(separator: "\n").count == 101 && g.contains("truncated"))
        let gr = tb.call(name: "grep", arguments: AIToolsTests.args(["path": many, "text": "hit"]))
        #expect(gr.split(separator: "\n").count == 101 && gr.contains("truncated"))
        try Data([0x61, 0, 0x62]).write(to: root.appendingPathComponent("bin.dat"))
        let big = root.appendingPathComponent("big.txt").path
        let p1 = tb.call(name: "read_file", arguments: AIToolsTests.args(["file": big]))
        #expect(p1.hasPrefix("file ") && p1.contains("page 1 of 3") && p1.count <= 6_000 + 40)
        #expect(tb.call(name: "read_file", arguments: AIToolsTests.args(["file": big, "page": 3])).contains("page 3 of 3"))
        #expect(tb.call(name: "read_file", arguments: AIToolsTests.args(["file": big, "page": 99])).contains("page 3 of 3"))     // clamped
        #expect(tb.call(name: "read_file", arguments: AIToolsTests.args(["file": root.appendingPathComponent("bin.dat").path])).hasPrefix("error"))
        // > 32 MiB: sparse file, never read
        let sp = root.appendingPathComponent("sparse.txt")
        _ = FileManager.default.createFile(atPath: sp.path, contents: nil)
        let h = try FileHandle(forWritingTo: sp); try h.truncate(atOffset: UInt64(AIToolbox.maxFileBytes) + 1); try h.close()
        #expect(tb.call(name: "read_file", arguments: AIToolsTests.args(["file": sp.path])).contains("32 MiB"))
        #expect(tb.call(name: "read_file", arguments: "{not json").hasPrefix("error"))
        #expect(tb.call(name: "read_file", arguments: String(repeating: "[", count: 70_000)).hasPrefix("error"))
        #expect(tb.call(name: "rm_rf", arguments: "{}").hasPrefix("error"))
        let capped = AIToolbox(isPlaceholder: { _ in false }, roots: [root], examinedCap: 50).call(name: "glob", arguments: AIToolsTests.args(["path": root.path, "pattern": "**"]))
        #expect(capped.contains("search stopped") && capped.split(separator: "\n").count <= 52)
        #expect(AIToolbox.maxExamined == 100_000 && AIToolbox.maxResults == 100 && AIToolbox.pageChars == 6_000)
    }

    @Test("M4-AC-04 PDF text comes from the injected adapter; without one the file is refused")
    func pdf() throws {
        let t = try TempDir.make(["r/x.pdf": .file("%PDF-1.4")])
        let root = t.path("r").resolvingSymlinksInPath(), f = root.appendingPathComponent("x.pdf").path
        #expect(AIToolbox(isPlaceholder: { _ in false }, roots: [root]).call(name: "read_file", arguments: AIToolsTests.args(["file": f])).hasPrefix("error"))
        #expect(AIToolbox(isPlaceholder: { _ in false }, roots: [root], pdfText: { _ in "pdf words" }).call(name: "read_file", arguments: AIToolsTests.args(["file": f])).contains("pdf words"))
    }

    @Test("M4-AC-04 glob is linear: pathological pattern over long names finishes fast")
    func globLinear() throws {
        let t = try TempDir.make([:])
        for i in 0..<25 { try t.add("r/\(String(repeating: "a", count: 40))\(i)", .file("x")) }
        let root = t.path("r").resolvingSymlinksInPath()
        let start = Date()   // the 10 s bound only catches a hang (backtracking blow-up), no speed claim
        let out = AIToolbox(isPlaceholder: { _ in false }, roots: [root]).call(name: "glob", arguments: Self.args(["path": root.path, "pattern": "*a*a*a*a*a*a*b"]))
        #expect(Date().timeIntervalSince(start) < 10 && out == "(no results)")
        let m = AIToolbox.globMatcher("**/A?*.TXT")!
        #expect(m("x/y/ab.txt") && !m("ab.txt") && AIToolbox.globMatcher("*.txt")!("A.TXT") && !AIToolbox.globMatcher("*.txt")!("d/a.txt"))
    }

    @Test("M4-AC-04 a cancelled walk stops before it has visited every entry")
    func cancelledWalk() async throws {
        let t = try TempDir.make([:])
        for i in 0..<20 { try t.add("r/f\(i).txt", .file("hit")) }
        let root = t.path("r").resolvingSymlinksInPath(), tb = AIToolbox(isPlaceholder: { _ in false }, roots: [root])
        let a = AIToolsTests.args(["path": root.path, "pattern": "*.txt"]), b = AIToolsTests.args(["path": root.path, "text": "hit"])
        let out = await Task { withUnsafeCurrentTask { $0?.cancel() }; return tb.call(name: "glob", arguments: a) }.value
        #expect(out.contains("cancelled") && !out.contains("f19.txt"))
        let g = await Task { withUnsafeCurrentTask { $0?.cancel() }; return tb.call(name: "grep", arguments: b) }.value
        #expect(g.contains("cancelled") && !g.contains("f0.txt"))
    }
}
