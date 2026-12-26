import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V16CommandLineParserTests {
    @Test("V16-AC-01 empty, plain run, and every plain cd form")
    func basics() {
        #expect(CommandLineParser.parse("") == .empty && CommandLineParser.parse("   ") == .empty)
        #expect(CommandLineParser.parse("ls -la") == .run("ls -la"))
        #expect(CommandLineParser.parse("cd") == .cd(.home))
        #expect(CommandLineParser.parse("cd -") == .back)
        let paths: [(String, String)] = [("cd ..", ".."), ("cd sub", "sub"), ("cd /usr/local", "/usr/local"), ("cd ~", "~"),
            ("cd ~/Downloads", "~/Downloads"), ("cd 'a b'", "a b"), ("cd \"a b\"", "a b"), ("cd a\\ b", "a b"),
            ("cd 'it'\\''s'", "it's"), ("  cd x  ", "x")]
        for (text, want) in paths { #expect(CommandLineParser.parse(text) == .cd(.path(want)), "\(text)") }
        for t in ["CD x", "cdx", "cd."] { #expect(CommandLineParser.parse(t) == .run(t), "\(t)") }
    }

    @Test("V16-AC-02 compound commands run, unsupported cd forms and multi-line text are refused")
    func compoundAndRefusals() {
        for t in ["cd x && ls", "cd x; ls", "cd x | cat", "cd x &", "cd x > out", "cd x 'y;z' ; ls", "cd 'unterminated", "echo 'a"] {
            #expect(CommandLineParser.parse(t) == .run(t), "\(t)")
        }
        for t in ["cd a b", "cd -P x", "cd -L", "cd $HOME", "cd \"$x\"", "cd `pwd`", "cd *", "cd ~bob", "cd {a,b}", "cd ''", "cd '~'"] {
            #expect(CommandLineParser.parse(t) == .refuse(.cdUnsupported), "\(t)")
        }
        // a `;` inside quotes is part of the name
        #expect(CommandLineParser.parse("cd 'a;b'") == .cd(.path("a;b")))
        for t in ["ls\nrm x", "ls\rx", "ls\u{0}x", "cd x\n"] { #expect(CommandLineParser.parse(t) == .refuse(.multiline), "\(t.debugDescription)") }
    }

    @Test("V16-AC-03 resolve is lexical and never touches the disk")
    func resolve() {
        let home = URL(fileURLWithPath: "/h/me")
        func r(_ t: CdTarget, _ f: String) -> String { CommandLineParser.resolve(t, folder: URL(fileURLWithPath: f), home: home).path }
        #expect(r(.path("sub"), "/x/y") == "/x/y/sub")
        #expect(r(.path(".."), "/x/y") == "/x")
        #expect(r(.path(".."), "/") == "/")
        #expect(r(.path("~"), "/x") == "/h/me" && r(.path("~/a"), "/x") == "/h/me/a" && r(.home, "/x") == "/h/me")
        #expect(r(.path("/abs/p"), "/x") == "/abs/p")
        #expect(r(.path("a b  "), "/x").hasSuffix("/a b  "))
        // no disk access: none of these folders exist
        #expect(r(.path("../nope/../z"), "/does/not/exist") == "/does/not/z")
    }

    @Test("V16-AC-03 title keeps 60 characters")
    func title() {
        #expect(CommandLineParser.title("ls") == "ls")
        #expect(CommandLineParser.title(String(repeating: "a", count: 61)) == String(repeating: "a", count: 60) + "…")
    }

    @Test("V16-AC-04 history: ignore rules, limit, navigation, codable, lossy decode, workspace keys")
    func history() throws {
        var h = CommandHistory()
        for t in ["", " secret", String(repeating: "a", count: 4097), "a", "a", "b", "a"] { h.record(t) }
        #expect(h.entries == ["a", "b", "a"])
        for i in 0..<150 { h.record("c\(i)") }
        #expect(h.entries.count == 100 && h.entries.last == "c149" && h.entries.first == "c50")
        let big = try JSONEncoder().encode((0..<1500).map { "h\($0)" })
        let decoded = try JSONDecoder().decode(CommandHistory.self, from: big).entries
        #expect(decoded.count == 100 && decoded.first == "h1400" && decoded.last == "h1499")
        var n = CommandHistory(); n.record("one"); n.record("two")
        #expect(n.newer() == nil)
        #expect(n.older(draft: "typed") == "two" && n.older(draft: "x") == "one" && n.older(draft: "x") == nil)
        #expect(n.newer() == "two" && n.newer() == "typed" && n.newer() == nil)
        let back = try JSONDecoder().decode(CommandHistory.self, from: JSONEncoder().encode(n))
        #expect(back == n)
        let lossy = try JSONDecoder().decode(CommandHistory.self, from: Data(#"["a", 5, null, "b"]"#.utf8))
        #expect(lossy.entries == ["a", "b"])
        let s = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json.removeValue(forKey: "commandHistory"); json.removeValue(forKey: "commandLineVisible")
        let old = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.commandHistory.entries.isEmpty && old.commandLineVisible)
    }
}

@Suite struct V16CommandLineNoPlaceholderTests {
    @Test("V16-AC-29 the command line never expands placeholders; % reaches zsh unchanged")
    func argvIsVerbatim() throws {
        let text = #"printf '%s\n' %d %% $HOME"#
        #expect(CommandLineParser.argv(text) == ["/bin/zsh", "-lc", text])
        guard FileManager.default.isExecutableFile(atPath: "/bin/zsh") else { return }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-fc", #"printf '%s|' %d %% %s"#]      // -f: no user startup files
        let out = Pipe(); p.standardOutput = out
        try p.run(); p.waitUntilExit()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "%d|%%|%s|")
    }
}
