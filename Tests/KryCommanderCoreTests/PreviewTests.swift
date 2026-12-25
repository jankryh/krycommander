import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct PreviewTests {
    static func u(_ n: String) -> URL { URL(fileURLWithPath: "/x/\(n)") }

    @Test("M3-AC-01 extension table and NUL sniffing")
    func kinds() {
        let t = Data("hello".utf8)
        #expect(PreviewKind.detect(url: Self.u("a.MD"), head: t) == .markdown)
        #expect(PreviewKind.detect(url: Self.u("a.swift"), head: t) == .code("swift"))
        #expect(PreviewKind.detect(url: Self.u("a.ts"), head: t) == .code("javascript"))
        #expect(PreviewKind.detect(url: Self.u("a.json"), head: t) == .json)
        #expect(PreviewKind.detect(url: Self.u("a.csv"), head: t) == .csv)
        #expect(PreviewKind.detect(url: Self.u("a.txt"), head: t) == .text)
        #expect(PreviewKind.detect(url: Self.u("a.heic"), head: Data([0, 1])) == .image)
        #expect(PreviewKind.detect(url: Self.u("a.pdf"), head: Data([0])) == .pdf)
        #expect(PreviewKind.detect(url: Self.u("a.xyz"), head: t) == .unsupported)
        #expect(PreviewKind.detect(url: Self.u("a.txt"), head: Data("ab\0cd".utf8)) == .binary)
        // NUL beyond the first 8 KiB is not looked at
        #expect(PreviewKind.detect(url: Self.u("a.txt"), head: Data(repeating: 65, count: 8192) + Data([0])) == .text)
        // UTF-16 with BOM has NULs but is text
        #expect(PreviewKind.detect(url: Self.u("a.txt"), head: Data([0xFF, 0xFE, 0x41, 0])) == .text)
    }

    @Test("M3-AC-02 JSON pretty keeps order and string contents; invalid reports an offset")
    func json() {
        let src = #"{"b":1,"a":[true,null,{"k":"x \" \u00e9 y"}],"e":{},"f":[],"n":-1.5e+3}"#
        let want = """
        {
          "b": 1,
          "a": [
            true,
            null,
            {
              "k": "x \\" \\u00e9 y"
            }
          ],
          "e": {},
          "f": [],
          "n": -1.5e+3
        }
        """
        #expect(JSONFormatter.pretty(src) == .pretty(want))
        #expect(JSONFormatter.pretty(#"{"a":1,}"#) == .invalid(offset: 7))
        for bad in ["{", "[1 2]", "01", "\"a\nb\"", "{'a':1}", "tru", "[1] x", "", "\"\\x\""] {
            guard case .invalid = JSONFormatter.pretty(bad) else { Issue.record("accepted \(bad.debugDescription)"); continue }
        }
    }

    /// macOS secondary threads get 512 KiB stacks: a recursive parser crashed there (signal 10).
    @Test("M3-AC-02 valid 5000-deep JSON formats on a 512 KiB stack; unclosed deep input is invalid")
    func deepJSON() {
        let n = 5000
        // 100 000-deep (over budget) also runs on the small stack; the iterative parser must not recurse
        let inputs = [String(repeating: "[", count: n) + String(repeating: "]", count: n),
                      String(repeating: "{\"a\":", count: n) + "1" + String(repeating: "}", count: n),
                      String(repeating: "[", count: n), String(repeating: "{\"a\":", count: n),
                      String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)]
        nonisolated(unsafe) var results: [JSONFormat] = []
        let done = DispatchSemaphore(value: 0)
        let t = Thread { results = inputs.map { JSONFormatter.pretty($0) }; done.signal() }
        t.stackSize = 512 * 1024
        t.start(); done.wait()
        for k in 0..<2 { if case .invalid = results[k] { Issue.record("valid deep input \(k) rejected") } }
        for k in 2..<4 { if case .pretty = results[k] { Issue.record("unclosed deep input \(k) accepted") } }
        #expect(results[4] == .unformatted)
    }

    @Test("M3-AC-02 pathological nesting: bounded time and output, still valid")
    func boundedPretty() {
        let n = 100_000
        for open in ["[", "{\"a\":"] {
            let close = open == "[" ? "]" : "}"
            let src = String(repeating: open, count: n) + (open == "[" ? "" : "1") + String(repeating: close, count: n)
            let t0 = Date()
            let r = JSONFormatter.pretty(src)
            #expect(Date().timeIntervalSince(t0) < 10)      // generous: catches runaway work, not load
            #expect(r == .unformatted)      // valid but over budget: neither .invalid nor a giant string
        }
        // indent is capped: no line carries more than 2*32 spaces
        guard case .pretty(let p) = JSONFormatter.pretty(String(repeating: "[", count: 1000) + String(repeating: "]", count: 1000))
        else { Issue.record("expected pretty"); return }
        #expect(p.utf8.count < 1_000_000 && !p.contains(String(repeating: " ", count: 65)))
        // lone surrogate escape: grammar-valid (RFC 8259)
        #expect(JSONFormatter.pretty(#"["\uD83D"]"#) == .pretty("[\n  \"\\uD83D\"\n]"))
    }

    @Test("M3-AC-03 CSV quotes, escapes, newlines in quotes, CRLF, delimiter, truncation")
    func csv() {
        let t = CSVParser.parse("a,\"b,\"\"q\"\"\",c\r\n1,\"x\ny\",\r\n")
        #expect(t.rows == [["a", "b,\"q\"", "c"], ["1", "x\ny", ""]] && t.delimiter == "," && !t.truncated)
        #expect(CSVParser.parse("a;b\n1;2").delimiter == ";" && CSVParser.parse("a;b\n1;2").rows == [["a", "b"], ["1", "2"]])
        #expect(CSVParser.parse("a\tb\n1\t2").delimiter == "\t")
        #expect(CSVParser.parse("\"a;b\",c\n").delimiter == ",")           // delimiters inside quotes do not count
        let big = String(repeating: "1,2\n", count: 12_000)
        let b = CSVParser.parse(big)
        #expect(b.rows.count == 10_000 && b.truncated)
        let exact = CSVParser.parse(String(repeating: "1,2\n", count: 10_000))
        #expect(exact.rows.count == 10_000 && !exact.truncated)
        #expect(CSVParser.parse("").rows.isEmpty)
    }

    @Test("M3-AC-04 tokens for six languages; unterminated input is safe")
    func tokens() {
        func kinds(_ s: String, _ l: String) -> [TokenKind] { SyntaxTokenizer.tokenize(s, language: l).map(\.kind) }
        #expect(kinds("let x = 42 // hi", "swift") == [.keyword, .number, .comment])
        #expect(kinds("def f(): return \"a\" # c", "python") == [.keyword, .keyword, .string, .comment])
        #expect(kinds("const a = 'x'; /* c */", "javascript") == [.keyword, .string, .comment])
        #expect(kinds(#"{"a": [1, true]}"#, "json") == [.string, .number, .keyword])
        #expect(kinds("k: yes # c\nu: a#b", "yaml") == [.keyword, .comment])
        #expect(kinds("if [ $# -gt 0 ]; then echo \"x\"; fi", "shell") == [.keyword, .number, .keyword, .keyword, .string, .keyword])
        let r = SyntaxTokenizer.tokenize("é = \"ü\"", language: "swift")
        #expect(r.map(\.range) == [4..<7])                                   // UTF-16 offsets
        for s in ["\"open", "/* open", "'''open", "\"a\\", "`x", "// c"] {
            for l in ["swift", "python", "javascript", "yaml", "shell", "json"] { _ = SyntaxTokenizer.tokenize(s, language: l) }
        }
        #expect(kinds("\"open\nlet", "swift") == [.string, .keyword])          // unterminated string ends at the line
        #expect(SyntaxTokenizer.tokenize("x", language: "cobol").isEmpty)
    }

    @Test("M3-AC-04 1 MiB tokenizes in bounded time")
    func speed() {
        let line = "let value = 12345 // comment \"str\" func if else\n"
        let s = String(repeating: line, count: (1 << 20) / line.utf8.count)
        let t0 = Date()   // the 10 s bound only catches a hang; it makes no speed claim (a busy machine must not fail it)
        let n = SyntaxTokenizer.tokenize(s, language: "swift").count
        #expect(n > 1000 && Date().timeIntervalSince(t0) < 10)
    }

    @Test("M3-AC-05 decoding: UTF-8, BOMs, UTF-16, undecodable, truncation")
    func decoding() {
        func text(_ d: Data) -> TextDecoding.Decoded? { if case .text(let x) = TextDecoding.decode(d) { x } else { nil } }
        #expect(text(Data("é".utf8))?.encoding == .utf8)
        #expect(text(Data([0xEF, 0xBB, 0xBF]) + Data("é".utf8)) == .init(text: "é", encoding: .utf8BOM, truncated: false))
        #expect(text(Data([0xFF, 0xFE, 0x41, 0x00, 0xE9, 0x00]))?.text == "Aé")
        #expect(text(Data([0xFE, 0xFF, 0x00, 0x41]))?.encoding == .utf16BE)
        #expect(TextDecoding.decode(Data([0xFF, 0xFE, 0xFF])) == .undecodable || text(Data([0xFF, 0xFE, 0xFF])) != nil)
        #expect(TextDecoding.decode(Data([0x80, 0x81])) == .undecodable)
        #expect(TextDecoding.decode(Data("a\0b".utf8)) == .undecodable)
        let big = Data(repeating: 0x61, count: TextDecoding.previewLimit + 10)
        #expect(text(big)?.truncated == true && text(big)?.text.utf8.count == TextDecoding.previewLimit)
        // cut inside a 2-byte scalar must still decode
        let cut = Data(repeating: 0x61, count: 3) + Data("é".utf8) + Data("zz".utf8)
        if case .text(let d) = TextDecoding.decode(cut, limit: 4) { #expect(d.truncated && d.text == "aaa") } else { Issue.record("cut failed") }
    }
}

@Suite struct GuardedSaveTests {
    func make(_ dir: TempDir, _ name: String, _ bytes: Data, perm: Int = 0o640) throws -> URL {
        let u = dir.url.appendingPathComponent(name)
        try bytes.write(to: u)
        try FileManager().setAttributes([.posixPermissions: perm], ofItemAtPath: u.path)
        return u
    }

    @Test("M3-AC-07 saves, keeps BOM, CRLF and permissions; no temp files left")
    func keeps() throws {
        let dir = try TempDir()
        let u = try make(dir, "a.txt", Data([0xEF, 0xBB, 0xBF]) + Data("one\r\ntwo\r\n".utf8))
        let l = try GuardedSave.load(u)
        #expect(l.text == "one\ntwo\n" && l.encoding == .utf8BOM && l.lineEnding == .crlf)
        let bytes = try GuardedSave.save(l, newText: "one\nTWO\nthree\n")
        #expect(try Data(contentsOf: u) == bytes)
        #expect(bytes == Data([0xEF, 0xBB, 0xBF]) + Data("one\r\nTWO\r\nthree\r\n".utf8))
        #expect(try FileManager().attributesOfItem(atPath: u.path)[.posixPermissions] as? Int == 0o640)
        #expect(try FileManager().contentsOfDirectory(atPath: dir.url.path) == ["a.txt"])
        // second save works from the rebased baseline
        _ = try GuardedSave.save(l.rebased(onto: bytes, text: "x"), newText: "y")
    }

    @Test("M3-AC-07 LF stays LF; UTF-16 round-trips")
    func lfAndUTF16() throws {
        let dir = try TempDir()
        let u = try make(dir, "a.txt", Data("a\nb\n".utf8))
        try GuardedSave.save(try GuardedSave.load(u), newText: "a\nc\n")
        #expect(try Data(contentsOf: u) == Data("a\nc\n".utf8))
        let w = try make(dir, "w.txt", TextDecoding.encode("hi\n", as: .utf16LE))
        try GuardedSave.save(try GuardedSave.load(w), newText: "ho\n")
        #expect(try Data(contentsOf: w) == TextDecoding.encode("ho\n", as: .utf16LE))
    }

    @Test("M3-AC-07 refuses when the file changed on disk")
    func stale() throws {
        let dir = try TempDir()
        let u = try make(dir, "a.txt", Data("one".utf8))
        let l = try GuardedSave.load(u)
        try Data("other".utf8).write(to: u)
        #expect(throws: CoreError.changedOnDisk(u.path)) { try GuardedSave.save(l, newText: "mine") }
        #expect(try String(contentsOf: u, encoding: .utf8) == "other")
    }

    @Test("M3-AC-07 refuses undecodable and oversized originals")
    func notEditable() throws {
        let dir = try TempDir()
        let bin = try make(dir, "b.txt", Data([0x80, 0x81, 0x82]))
        #expect(throws: CoreError.notEditable(bin.path)) { try GuardedSave.load(bin) }
        let big = try make(dir, "big.txt", Data(repeating: 0x61, count: GuardedSave.editLimit + 1))
        #expect(throws: CoreError.notEditable(big.path)) { try GuardedSave.load(big) }
        let ok = try make(dir, "edge.txt", Data(repeating: 0x61, count: GuardedSave.editLimit))
        #expect(throws: Never.self) { try GuardedSave.load(ok) }
    }

    @Test("M3-AC-07 a huge file is refused without being read into memory")
    func hugeSparse() throws {
        let dir = try TempDir()
        let u = dir.url.appendingPathComponent("huge.log")
        FileManager().createFile(atPath: u.path, contents: nil)
        let h = try FileHandle(forWritingTo: u); try h.truncate(atOffset: 1 << 30); try h.close()   // 1 GiB sparse
        func rssBytes() -> Int {
            var r = rusage()
            #if os(macOS)
            getrusage(RUSAGE_SELF, &r); return r.ru_maxrss                    // bytes
            #else
            getrusage(RUSAGE_SELF.rawValue, &r); return r.ru_maxrss * 1024    // KiB
            #endif
        }
        let before = rssBytes()
        #expect(throws: CoreError.notEditable(u.path)) { try GuardedSave.load(u) }
        #expect(rssBytes() - before < 256 << 20)       // reading the file would add 1 GiB
    }

    @Test("M3-AC-07 .json with invalid new content is refused, valid is saved")
    func jsonGuard() throws {
        let dir = try TempDir()
        let u = try make(dir, "a.json", Data("{}".utf8))
        let l = try GuardedSave.load(u)
        #expect(throws: CoreError.invalidContent(u.path)) { try GuardedSave.save(l, newText: "{") }
        #expect(try String(contentsOf: u, encoding: .utf8) == "{}")
        try GuardedSave.save(l, newText: "{\"a\":1}")
    }

    @Test("M3-AC-07 saving through a symlink keeps the link")
    func symlink() throws {
        let dir = try TempDir()
        let real = try make(dir, "real.txt", Data("a".utf8))
        let link = dir.url.appendingPathComponent("link.txt")
        try FileManager().createSymbolicLink(at: link, withDestinationURL: real)
        try GuardedSave.save(try GuardedSave.load(link), newText: "b")
        #expect(try FileManager().destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(try String(contentsOf: real, encoding: .utf8) == "b")
    }
}
