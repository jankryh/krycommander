import Testing
import Foundation
@testable import KryCommanderCore

/// Records every chunk read (path, offset, length); delegates to the real file reader.
final class RecordingReader: ChunkReader, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var log: [(String, Int64, Int)] = []
    var onRead: (@Sendable (String) -> Void)?
    func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
        lock.withLock { log.append((url.lastPathComponent, offset, length)) }
        onRead?(url.lastPathComponent)
        return try FileChunkReader().read(url, offset: offset, length: length)
    }
    func reads(of name: String) -> [(Int64, Int)] { lock.withLock { log.filter { $0.0 == name }.map { ($0.1, $0.2) } } }
    var names: [String] { lock.withLock { log.map(\.0) } }
}

@Suite struct ContentSearchTests {
    static func run(_ root: URL, _ spec: ContentSearchSpec, reader: any ChunkReader = FileChunkReader(),
                    placeholder: (URL) -> Bool = { _ in false }) throws -> (events: [ContentEvent], outcome: ContentSearch.Outcome) {
        var ev: [ContentEvent] = []
        let o = try ContentSearch.walk(root: root, spec: spec, reader: reader, isPlaceholder: placeholder, shouldStop: { false }, emit: { ev.append($0) })
        return (ev, o)
    }
    static func hits(_ e: [ContentEvent]) -> [ContentHit] { e.compactMap { if case .hit(let h) = $0 { h } else { nil } } }
    static func skips(_ e: [ContentEvent]) -> [String: SkipReason] {
        Dictionary(uniqueKeysWithValues: e.compactMap { if case .skipped(let u, let r) = $0 { (u.lastPathComponent, r) } else { nil } })
    }

    @Test("V14-AC-01 literal search: hits carry url, line, ranges and snippet; two matches in a line are one hit; case rules")
    func literal() throws {
        let t = try TempDir.make(["a.txt": .file("one\nthe Needle here\nx"), "b.txt": .file("needle needle"), "c/d.txt": .file("NEEDLE"),
                                  "e.txt": .file("nothing"), "f.txt": .file("hay")])
        let r = try Self.run(t.url, ContentSearchSpec(text: "needle"))
        let h = Self.hits(r.events)
        #expect(Set(h.map { $0.url.lastPathComponent }) == ["a.txt", "b.txt", "d.txt"] && h.count == 3)
        let a = try #require(h.first { $0.url.lastPathComponent == "a.txt" })
        #expect(a.line == 2 && a.snippet == "the Needle here" && a.ranges == [4..<10])
        let b = try #require(h.first { $0.url.lastPathComponent == "b.txt" })
        #expect(b.line == 1 && b.ranges == [0..<6, 7..<13])
        var cs = ContentSearchSpec(text: "needle"); cs.caseSensitive = true
        #expect(Self.hits(try Self.run(t.url, cs).events).map { $0.url.lastPathComponent } == ["b.txt"])
        #expect(r.outcome.searched == 5 && r.outcome.skipped == 0)
    }

    @Test("V14-AC-02 regex, invalid pattern before any read, whole word, Czech word, 200-character snippet")
    func patterns() throws {
        let t = try TempDir.make(["a.txt": .file("color\ncolour\ncolr")])
        var re = ContentSearchSpec(text: "colou?r"); re.regex = true
        #expect(Self.hits(try Self.run(t.url, re).events).map(\.line) == [1, 2])
        let rd = RecordingReader()
        var bad = ContentSearchSpec(text: "(unclosed"); bad.regex = true
        #expect(throws: CoreError.invalidPattern("(unclosed")) { _ = try Self.run(t.url, bad, reader: rd) }
        #expect(rd.names.isEmpty)
        #expect(throws: CoreError.invalidPattern("")) { _ = try ContentSearch.compile(ContentSearchSpec(text: "")) }

        let w = try TempDir.make(["w.txt": .file("foo.bar\n(foo)\nfood\n_foo\nxfoo\nfoo")])
        var ww = ContentSearchSpec(text: "foo"); ww.wholeWord = true
        #expect(Self.hits(try Self.run(w.url, ww).events).map(\.line) == [1, 2, 6])
        var wr = ww; wr.regex = true
        #expect(Self.hits(try Self.run(w.url, wr).events).map(\.line) == [1, 2, 6])
        let c = try TempDir.make(["c.txt": .file("horký čaj.\nčajník\nčajů\nščaj")])
        var cz = ContentSearchSpec(text: "čaj"); cz.wholeWord = true
        #expect(Self.hits(try Self.run(c.url, cz).events).map(\.line) == [1])

        let long = String(repeating: "a", count: 250) + "NEEDLE" + String(repeating: "b", count: 250)
        let l = try TempDir.make(["l.txt": .file(long)])
        let hit = try #require(Self.hits(try Self.run(l.url, ContentSearchSpec(text: "needle")).events).first)
        #expect(hit.snippet.count <= 200 && hit.snippet.contains("NEEDLE") && hit.snippet.hasPrefix("…") && hit.snippet.hasSuffix("…"))
        let r = try #require(hit.ranges.first)
        #expect(String(Array(hit.snippet)[r]) == "NEEDLE")
    }

    /// Runs `work` on its own thread and waits at most `limit`: a hang fails the test instead of stalling the run.
    static func finishes(within limit: TimeInterval, _ work: @escaping @Sendable () -> Void) -> (done: Bool, seconds: Double) {
        let sem = DispatchSemaphore(value: 0), t0 = Date()
        Thread.detachNewThread { work(); sem.signal() }
        let done = sem.wait(timeout: .now() + limit) == .success
        return (done, Date().timeIntervalSince(t0))
    }

    @Test("V14-AC-02 a catastrophic regex is cut off by the step and file budgets, the search ends and later files are still read")
    func redos() throws {
        let hot = (0..<200).map { _ in String(repeating: "a", count: 2000) + "!" }.joined(separator: "\n")
        let t = try TempDir.make(["a.txt": .file(hot), "b.txt": .file("(a*)*b marker")])
        var s = ContentSearchSpec(text: "(a*)*b"); s.regex = true
        let box = Box<(events: [ContentEvent], outcome: ContentSearch.Outcome)?>(nil)
        let url = t.url
        let spec = s
        let r = Self.finishes(within: 8) { box.value = try? Self.run(url, spec) }
        #expect(r.done, "the walk did not end within the bound")
        guard r.done, let out = box.value else { return }
        #expect(out.outcome.searched == 1 && out.outcome.skipped == 1 && !out.outcome.stopped)
        #expect(Self.skips(out.events)["a.txt"] == .regexTimeout)
        #expect(Self.hits(out.events).map { $0.url.lastPathComponent } == ["b.txt"])
    }

    @Test("V14-AC-02 a file of ordinary lines is searched in full by a plain regex (no wall-clock file budget); only lines out of budget count")
    func ordinaryFileNotSkipped() throws {
        let body = (0..<20_000).map { "ordinary log line number \($0) with some text" }.joined(separator: "\n") + "\nERROR code 4711"
        let t = try TempDir.make(["big.log": .file(body)])
        var s = ContentSearchSpec(text: #"ERROR code \d+"#); s.regex = true
        let r = try Self.run(t.url, s)
        #expect(Self.skips(r.events).isEmpty && r.outcome.searched == 1 && r.outcome.skipped == 0)
        #expect(Self.hits(r.events).map(\.line) == [20_001])
        // With a line budget already used up, every line is given up: after `regexFileTimeouts` of them the file is skipped (a count, not a clock).
        var ev: [ContentEvent] = []
        let o = try ContentSearch.walk(root: t.url, spec: s, isPlaceholder: { _ in false }, shouldStop: { false }, lineBudget: -1, emit: { ev.append($0) })
        #expect(o.searched == 0 && o.skipped == 1 && Self.skips(ev)["big.log"] == .regexTimeout)
    }

    @Test("V14-AC-01 a plain (literal) search never times out: an expired line budget keeps every hit and skips no file")
    func literalIgnoresLineBudget() throws {
        let body = (0..<2_000).map { $0 % 100 == 0 ? "needle at \($0)" : "hay \($0)" }.joined(separator: "\n")
        let t = try TempDir.make(["f.txt": .file(body)])
        for whole in [false, true] {
            var s = ContentSearchSpec(text: "needle"); s.wholeWord = whole
            var ev: [ContentEvent] = []
            let o = try ContentSearch.walk(root: t.url, spec: s, isPlaceholder: { _ in false }, shouldStop: { false }, lineBudget: -1, emit: { ev.append($0) })
            #expect(o.searched == 1 && o.skipped == 0 && Self.skips(ev).isEmpty)
            #expect(Self.hits(ev).count == 20)
        }
    }

    @Test("V14-AC-02 stalled lines that are not in a row do not skip the file")
    func scatteredStallsKeepFile() throws {
        let hot = String(repeating: "a", count: 2000) + "!", ok = "fine line"
        let t = try TempDir.make(["a.txt": .file([hot, hot, ok, hot, hot, ok, "(a*)*b end"].joined(separator: "\n"))])
        var s = ContentSearchSpec(text: "(a*)*b"); s.regex = true
        let r = try Self.run(t.url, s)
        #expect(Self.skips(r.events).isEmpty && r.outcome.searched == 1)
        #expect(Self.hits(r.events).map(\.line) == [7])
    }

    @Test("V14-AC-02 a regex line that runs out of budget keeps the ranges found before the give-up")
    func timedOutRegexKeepsHits() throws {
        let t = try TempDir.make(["f.txt": .file("abc abc")])
        var s = ContentSearchSpec(text: "abc"); s.regex = true
        var ev: [ContentEvent] = []
        _ = try ContentSearch.walk(root: t.url, spec: s, isPlaceholder: { _ in false }, shouldStop: { false }, lineBudget: -1, emit: { ev.append($0) })
        #expect(Self.hits(ev).first?.ranges.count == 1, "the match found before the give-up must survive")
    }

    @Test("V14-AC-02 stalled lines that are not in a row still skip the file once the per-file total is reached")
    func alternatingStallsSkipAtCap() throws {
        let hot = String(repeating: "a", count: 2000) + "!"
        let body = (0..<ContentSearch.regexFileTimeoutsTotal).flatMap { _ in [hot, "fine line"] }.joined(separator: "\n")
        let t = try TempDir.make(["a.txt": .file(body)])
        var s = ContentSearchSpec(text: "(a*)*b"); s.regex = true
        let r = try Self.run(t.url, s)
        #expect(Self.skips(r.events)["a.txt"] == .regexTimeout && r.outcome.searched == 0 && r.outcome.skipped == 1)
    }

    @Test("V14-AC-02 a match past 10,000 characters of a long line is found (no silent cut-off)")
    func longLineSearchedInFull() throws {
        let t = try TempDir.make(["l.txt": .file(String(repeating: "x", count: 20_000) + " needle")])
        let r = try Self.run(t.url, ContentSearchSpec(text: "needle"))
        #expect(Self.hits(r.events).map(\.line) == [1])
    }

    @Test("V14-AC-02 cancel latency: a ReDoS file stops at the next line after the request (polls counted, not timed)")
    func cancelLatency() throws {
        let hot = (0..<200).map { _ in String(repeating: "a", count: 2000) + "!" }.joined(separator: "\n")
        let t = try TempDir.make(["a.txt": .file(hot)])
        var s = ContentSearchSpec(text: "(a*)*b"); s.regex = true
        let url = t.url, spec = s
        let calls = Box<Int>(0), box = Box<ContentSearch.Outcome?>(nil)
        let flipAt = 4          // folder, file, line 1, line 2: the request arrives before line 2 is grepped
        // Only a hang guard, never a pass/fail threshold: a regression waits for the 1,024-line poll or the file give-up, seconds at most.
        let r = Self.finishes(within: 20) {
            box.value = try? ContentSearch.walk(root: url, spec: spec, isPlaceholder: { _ in false },
                                                shouldStop: { calls.value += 1; return calls.value >= flipAt }, emit: { _ in })
        }
        #expect(r.done)
        #expect(box.value?.stopped == true)
        #expect(calls.value - flipAt <= 0, "polled \(calls.value - flipAt) more times after the request")
    }

    @Test("V14-AC-03 decoding: UTF-8, BOMs, Windows-1250 and ISO-8859-2 are found; code page choice; line endings")
    func encodings() throws {
        let text = "Příliš žluťoučký kůň"
        let w1250 = LegacyEncoding.windows1250, l2 = LegacyEncoding.isoLatin2
        func bytes(_ table: LegacyEncoding) -> Data {
            Data(text.unicodeScalars.map { sc -> UInt8 in
                if sc.value < 0x80 { return UInt8(sc.value) }
                return (0x80...0xFF).first { table.decode(Data([UInt8($0)])) == String(sc) }.map(UInt8.init) ?? 0x3F
            })
        }
        let fixtures: [String: Data] = [
            "utf8": Data(text.utf8), "bom": Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8),
            "le": TextDecoding.encode(text, as: .utf16LE), "be": TextDecoding.encode(text, as: .utf16BE),
            "w1250": bytes(w1250), "l2": bytes(l2),
        ]
        let t = try TempDir()
        for (n, d) in fixtures { try d.write(to: t.path(n + ".txt")) }
        let r = try Self.run(t.url, ContentSearchSpec(text: "žluťoučký"))
        #expect(Set(Self.hits(r.events).map { $0.url.lastPathComponent }) == Set(fixtures.keys.map { $0 + ".txt" }), "\(Self.skips(r.events))")
        // ž (0x9E in Windows-1250) selects Windows-1250; ISO-8859-2 text without 0x80...0x9F stays ISO-8859-2.
        #expect(LegacyEncoding.pick(bytes(w1250)) == .windows1250 && LegacyEncoding.pick(bytes(l2)) == .isoLatin2)
        #expect(w1250.decode(Data([0x8A, 0x9D, 0xE8])) == "Šťč" && l2.decode(Data([0xA9, 0xBB, 0xE8])) == "Šťč")
        // Preview and editor stay strict: no legacy fallback by default.
        #expect(TextDecoding.decode(bytes(w1250)) == .undecodable)
        if case .text(let d) = TextDecoding.decode(bytes(w1250), legacyFallback: true) { #expect(d.encoding == .windows1250 && d.text == text) } else { Issue.record("not decoded") }
        for (name, sep) in [("lf", "\n"), ("crlf", "\r\n"), ("cr", "\r")] {
            let f = try TempDir.make(["f.txt": .file("a\(sep)b\(sep)needle\(sep)d")])
            #expect(Self.hits(try Self.run(f.url, ContentSearchSpec(text: "needle")).events).map(\.line) == [3], "\(name)")
        }
    }

    @Test("V14-AC-04 binary, too large and not-downloaded files are skipped; none is read past the 8 KiB sniff, placeholders not at all")
    func skipping() throws {
        var bin = Data("text".utf8); bin.append(0); bin.append(Data(repeating: 0x61, count: 20_000)); bin.append(Data("needle".utf8))   // larger than the sniff
        let t = try TempDir.make(["ok.txt": .file("needle"), "big.txt": .bytes(40_000), "cloud.txt": .file("needle"), ".gone.txt.icloud": .file("x")])
        try bin.write(to: t.path("bin.dat"))
        var spec = ContentSearchSpec(text: "needle"); spec.maxFileSize = 30_000; spec.includeHidden = false
        let rd = RecordingReader()
        let r = try Self.run(t.url, spec, reader: rd, placeholder: { $0.lastPathComponent == "cloud.txt" })
        #expect(Self.skips(r.events) == ["big.txt": .tooLarge, "cloud.txt": .notDownloaded, ".gone.txt.icloud": .notDownloaded, "bin.dat": .binary])
        #expect(Self.hits(r.events).map { $0.url.lastPathComponent } == ["ok.txt"])
        #expect(rd.reads(of: "cloud.txt").isEmpty && rd.reads(of: ".gone.txt.icloud").isEmpty && rd.reads(of: "big.txt").isEmpty)
        #expect(rd.reads(of: "bin.dat").allSatisfy { $0.0 == 0 && $0.1 <= ContentSearch.sniffBytes })
        #expect(r.outcome.skipped == 4 && r.outcome.searched == 1)
        // UTF-16 with a BOM contains NULs and is not binary.
        let u = try TempDir(); try TextDecoding.encode("needle", as: .utf16LE).write(to: u.path("u.txt"))
        #expect(Self.hits(try Self.run(u.url, ContentSearchSpec(text: "needle")).events).count == 1)
    }

    @Test("V14-AC-05 name filter, subfolders, hidden files, symlinks and unreadable folders")
    func walking() throws {
        let outside = try TempDir.make(["x.swift": .file("needle")])
        let t = try TempDir.make(["a.swift": .file("needle"), "b.md": .file("needle"), "c.txt": .file("needle"), "sub/d.swift": .file("needle"),
                                  ".hid.swift": .file("needle"), "link.swift": .symlink(outside.path("x.swift").path),
                                  "locked/e.swift": .file("needle"), "locked2/": .folder])
        func names(_ s: ContentSearchSpec) throws -> Set<String> { Set(Self.hits(try Self.run(t.url, s).events).map { $0.url.lastPathComponent }) }
        var s = ContentSearchSpec(text: "needle"); s.nameFilter = "*.swift;*.md"
        #expect(try names(s) == ["a.swift", "b.md", "d.swift", "e.swift"])
        s.recursive = false
        #expect(try names(s) == ["a.swift", "b.md"])
        s.recursive = true; s.includeHidden = true
        #expect(try names(s).contains(".hid.swift"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: t.path("locked").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: t.path("locked").path) }
        s.includeHidden = false
        let got = try names(s)           // as root the folder is readable anyway; the search must end normally either way
        #expect(got.isSuperset(of: ["a.swift", "b.md", "d.swift"]) && !got.contains("link.swift") && !got.contains("x.swift"))
    }

    @Test("V14-AC-06 stream: first hit before the last file is read, cancel ends with CancellationError, maxHits truncates last, finished carries counts")
    func streaming() async throws {
        var items: [String: Fixture] = [:]
        for i in 0..<20 { items[String(format: "f%02d.txt", i)] = .file("needle \(i)") }
        let t = try TempDir.make(items)
        // order: the hit of f00 is emitted before f19 is read
        var order: [String] = []
        let rd = RecordingReader()
        _ = try ContentSearch.walk(root: t.url, spec: ContentSearchSpec(text: "needle"), reader: rd, isPlaceholder: { _ in false },
                                   shouldStop: { false }, emit: { if case .hit(let h) = $0 { order.append("hit:" + h.url.lastPathComponent + "@\(rd.names.count)") } })
        #expect(order.first == "hit:f00.txt@1" && order.count == 20)      // one read for f00 (file under 8 KiB), none of f19 yet

        var all: [ContentEvent] = []
        for try await e in ContentSearch.search(root: t.url, spec: ContentSearchSpec(text: "needle"), isPlaceholder: { _ in false }) { all.append(e) }
        #expect(all.last == .finished(searched: 20, skipped: 0) && Self.hits(all).count == 20)

        var cap = ContentSearchSpec(text: "needle"); cap.maxHits = 3
        var capped: [ContentEvent] = []
        for try await e in ContentSearch.search(root: t.url, spec: cap, isPlaceholder: { _ in false }) { capped.append(e) }
        #expect(Self.hits(capped).count == 3 && capped.last == .truncated)

        // cancel the consumer at the first hit: the stream ends and the producer walk is cancelled (onTermination).
        // 3000 files: far more than the stream buffers before the cancel lands (same approach as the name search test).
        var many: [String: Fixture] = [:]
        for i in 0..<3000 { many["d\(i)/f.txt"] = .file("needle") }
        let big = try TempDir.make(many)
        let task = Task { () -> Int in
            var n = 0
            do { for try await e in ContentSearch.search(root: big.url, spec: ContentSearchSpec(text: "needle"), isPlaceholder: { _ in false }) {
                if case .hit = e { n += 1; if n == 1 { withUnsafeCurrentTask { $0?.cancel() } } }
            } } catch {}
            return n
        }
        #expect(await task.value < 3000)
        // the walk itself polls shouldStop per file
        var seen = 0
        let o = try ContentSearch.walk(root: t.url, spec: ContentSearchSpec(text: "needle"), isPlaceholder: { _ in false },
                                       shouldStop: { seen >= 3 }, emit: { if case .hit = $0 { seen += 1 } })
        #expect(o.stopped && seen == 3)
    }
}
