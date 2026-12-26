import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct TextDiffTests {
    static func kinds(_ l: String, _ r: String, _ o: DiffOptions = DiffOptions()) -> [String] {
        TextDiff.diff(left: l, right: r, options: o).rows.map { row in
            let k = ["equal": "=", "insert": "+", "delete": "-", "changed": "~"][String(describing: row.kind)]!
            return "\(k)\(row.left.map(String.init) ?? "_"),\(row.right.map(String.init) ?? "_")"
        }
    }

    @Test("V14-AC-10 aligned rows: identical, insert at start / middle / end, delete, change, mixed, empty vs non-empty")
    func rows() {
        #expect(Self.kinds("a\nb\n", "a\nb\n") == ["=1,1", "=2,2"])
        #expect(Self.kinds("b\nc", "a\nb\nc") == ["+_,1", "=1,2", "=2,3"])
        #expect(Self.kinds("a\nc", "a\nb\nc") == ["=1,1", "+_,2", "=2,3"])
        #expect(Self.kinds("a\nb", "a\nb\nc") == ["=1,1", "=2,2", "+_,3"])
        #expect(Self.kinds("a\nb\nc", "a\nc") == ["=1,1", "-2,_", "=3,2"])
        #expect(Self.kinds("a\nb\nc", "a\nX\nc") == ["=1,1", "~2,2", "=3,3"])
        // unequal change block: paired in order, the rest padded
        #expect(Self.kinds("a\nb1\nb2\nb3\nz", "a\nX\nz") == ["=1,1", "~2,2", "-3,_", "-4,_", "=5,3"])
        #expect(Self.kinds("a\nb\nz", "a\nX\nY\nZ\nz") == ["=1,1", "~2,2", "+_,3", "+_,4", "=3,5"])
        // mixed: one change block and one pure insert further down
        #expect(Self.kinds("1\n2\n3\n4\n5", "1\nX\n3\n4\nnew\n5") == ["=1,1", "~2,2", "=3,3", "=4,4", "+_,5", "=5,6"])
        #expect(Self.kinds("", "a\nb") == ["+_,1", "+_,2"])
        #expect(Self.kinds("a", "") == ["-1,_"] && Self.kinds("", "").isEmpty)
    }

    @Test("V14-AC-11 ignore whitespace compares without any whitespace; CRLF vs LF is equal and flagged")
    func whitespace() {
        let on = DiffOptions(ignoreWhitespace: true)
        #expect(Self.kinds("a  b", "a b") == ["~1,1"] && Self.kinds("a  b", "a b", on) == ["=1,1"])
        #expect(Self.kinds("a b  ", "a b") == ["~1,1"] && Self.kinds("a b  ", "a b", on) == ["=1,1"])
        #expect(Self.kinds("a\tb", "a b") == ["~1,1"] && Self.kinds("a\tb", "a b", on) == ["=1,1"])
        #expect(Self.kinds("ab", "a c", on) == ["~1,1"])
        let crlf = TextDiff.diff(left: "a\r\nb\r\n", right: "a\nb\n")
        #expect(crlf.rows.allSatisfy { $0.kind == .equal } && crlf.lineEndingsDiffer && crlf.changeCount == 0)
        #expect(!TextDiff.diff(left: "a\nb", right: "a\nb").lineEndingsDiffer)
    }

    @Test("V14-AC-12 inline ranges count grapheme clusters; a line over 1,000 characters is one whole-line range")
    func inline() {
        let r = TextDiff.inlineRanges(old: "let x = 1", new: "let y = 1")
        #expect(r.old == [4..<5] && r.new == [4..<5])
        let cz = TextDiff.inlineRanges(old: "kůň 😀 a", new: "kůň 😀 b")
        #expect(cz.old == [6..<7] && cz.new == [6..<7])                       // ů and the emoji are one character each
        let emoji = TextDiff.inlineRanges(old: "a😀b", new: "a🎉b")
        #expect(emoji.old == [1..<2] && emoji.new == [1..<2])
        let long = String(repeating: "a", count: 1001)
        let w = TextDiff.inlineRanges(old: long, new: long + "b")
        #expect(w.old == [0..<1001] && w.new == [0..<1002])
        let edge = String(repeating: "a", count: 999)
        #expect(TextDiff.inlineRanges(old: edge, new: edge + "b").new == [999..<1000])   // 1,000 characters is still inline
    }

    @Test("V14-AC-13 blocks, next and previous: first row of each change run, nil past the ends")
    func blocks() {
        let d = TextDiff.diff(left: "1\n2\n3\n4\n5\n6\n7", right: "1\nX\n3\n4\n5\nY\nZ\n7")
        #expect(d.blocks == [1, 5] && d.changeCount == 2)
        #expect(d.next(after: -1) == 1 && d.next(after: 1) == 5 && d.next(after: 5) == nil)
        #expect(d.previous(before: 99) == 5 && d.previous(before: 5) == 1 && d.previous(before: 1) == nil)
        #expect(TextDiff.diff(left: "a", right: "a").blocks.isEmpty)
    }

    @Test("V14-AC-10 hang guard: a pair at the line limit finishes, for a few edits and for two unrelated files")
    func limits() {
        // No timing claim: a hang would stall the run, and the work budget is what prevents it.
        let base = (0..<50_000).map { "line \($0)" }
        var edited = base; for i in stride(from: 0, to: 50_000, by: 1_000) { edited[i] = "changed \(i)" }
        let few = TextDiff.diff(left: base.joined(separator: "\n"), right: edited.joined(separator: "\n"))
        #expect(few.changeCount == 50 && few.rows.count == 50_000)
        let other = (0..<50_000).map { "other \($0)" }
        let all = TextDiff.diff(left: base.joined(separator: "\n"), right: other.joined(separator: "\n"))
        #expect(all.rows.count == 50_000 && all.changeCount == 1 && all.rows.allSatisfy { $0.kind == .changed })
    }
}

final class Box<T>: @unchecked Sendable {   // one writer, read after the semaphore wait
    var value: T
    init(_ v: T) { value = v }
}

@Suite struct FileCompareDiffBoundTests {
    /// Rows cover both sides in order, exactly once; equal rows hold equal lines.
    static func valid(_ d: DiffResult) -> Bool {
        var l = 0, r = 0
        for row in d.rows {
            if let a = row.left { l += 1; if a != l { return false } }
            if let b = row.right { r += 1; if b != r { return false } }
            if row.kind == .equal, d.leftLines[row.left! - 1] != d.rightLines[row.right! - 1] { return false }
        }
        return l == d.leftLines.count && r == d.rightLines.count
    }

    @Test("V14-AC-10 a reordered pair at the line limit ends within a bound and still aligns")
    func reordered() {
        let base = (0..<50_000).map { "line \($0)" }
        let cases = [("reversed", Array(base.reversed())), ("halves", Array(base[25_000...] + base[..<25_000]))]
        for (name, other) in cases {
            let box = Box<DiffResult?>(nil)
            let l = base.joined(separator: "\n"), r = other.joined(separator: "\n")
            let res = ContentSearchTests.finishes(within: 15) { box.value = TextDiff.diff(left: l, right: r) }
            #expect(res.done, "\(name) did not end within the bound")
            guard res.done, let d = box.value else { continue }
            #expect(Self.valid(d), "\(name) alignment")
        }
    }

    @Test("V14-AC-10 a small reordering is still diffed exactly; a stop request throws")
    func exactAndCancel() throws {
        let d = TextDiff.diff(left: "a\nb\nc\nd", right: "a\nc\nb\nd")
        #expect(Self.valid(d) && d.rows.filter { $0.kind != .equal }.count == 2)
        #expect(throws: CancellationError.self) { _ = try TextDiff.diff(left: "a\nb", right: "b\na", shouldStop: { true }) }
    }

    @Test("V14-AC-10 FileCompare.prepare of a cancelled task throws CancellationError")
    func prepareCancel() async throws {
        let l = (0..<20_000).map { "line \($0)" }
        let t = try TempDir.make(["l.txt": .file(l.joined(separator: "\n")), "r.txt": .file(l.reversed().joined(separator: "\n"))])
        let task = Task { () async throws -> PreparedCompare in
            while !Task.isCancelled { await Task.yield() }
            return try await FileCompare.prepare(left: t.url.appendingPathComponent("l.txt"), right: t.url.appendingPathComponent("r.txt"), isPlaceholder: { _ in false })
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

/// Counts every chunk read.
final class CountingChunkReader: ChunkReader, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var n = 0, bytes = 0
    var count: Int { lock.withLock { n } }
    func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
        lock.withLock { n += 1; bytes += length }
        return try FileChunkReader().read(url, offset: offset, length: length)
    }
}

@Suite struct FileCompareTests {
    static func prepare(_ t: TempDir, reader: any ChunkReader = FileChunkReader(), limits: CompareLimits = CompareLimits()) async throws -> PreparedCompare {
        try await FileCompare.prepare(left: t.path("a"), right: t.path("b"), reader: reader, limits: limits, isPlaceholder: { _ in false })
    }

    @Test("V14-AC-14 text within limits is diffed; over the byte or the line limit is tooLarge; placeholder is notDownloaded")
    func text() async throws {
        let t = try TempDir.make(["a": .file("x\ny"), "b": .file("x\nz")])
        guard case .text(let d) = try await Self.prepare(t) else { Issue.record("not text"); return }
        #expect(d.changeCount == 1)
        var small = CompareLimits(); small.maxBytes = 2
        #expect(try await Self.prepare(t, limits: small) == .tooLarge)
        var few = CompareLimits(); few.maxLines = 1
        #expect(try await Self.prepare(t, limits: few) == .tooLarge)
        let p = try await FileCompare.prepare(left: t.path("a"), right: t.path("b"), isPlaceholder: { $0.lastPathComponent == "b" })
        #expect(p == .notDownloaded)
        // the size is checked before the content is read: a too-large pair costs only the two 8 KiB sniffs
        let big = try TempDir.make(["a": .bytes(0), "b": .file(String(repeating: "x", count: 5000))])
        try Data(repeating: 0x61, count: 5000).write(to: big.path("a"))
        let rd = CountingChunkReader()
        var tiny = CompareLimits(); tiny.maxBytes = 100
        #expect(try await Self.prepare(big, reader: rd, limits: tiny) == .tooLarge && rd.count == 2)
    }

    @Test("V14-AC-14 binary: identical is nil, the first differing offset otherwise, the shorter size for an equal prefix; stops at the first differing chunk")
    func binary() async throws {
        let t = try TempDir()
        func put(_ n: String, _ d: Data) throws { try d.write(to: t.path(n)) }
        var a = Data([0, 1, 2, 3]), b = a
        try put("a", a); try put("b", b)
        #expect(try await Self.prepare(t) == .binary(firstDifference: nil))
        b[3] = 9; try put("b", b)
        #expect(try await Self.prepare(t) == .binary(firstDifference: 3))
        try put("b", a + Data([5]))
        #expect(try await Self.prepare(t) == .binary(firstDifference: 4))          // equal prefix, different length
        // three 64 KiB chunks; the difference sits in the second: the third is never read
        a = Data(repeating: 0, count: 3 * FolderCompare.chunkSize); b = a; b[FolderCompare.chunkSize + 10] = 1
        try put("a", a); try put("b", b)
        let rd = CountingChunkReader()
        #expect(try await Self.prepare(t, reader: rd) == .binary(firstDifference: Int64(FolderCompare.chunkSize + 10)))
        #expect(rd.count == 2 * 2 + 2)                                              // 2 sniffs + 2 chunks per side
        // a text pair with an invalid-UTF-8 byte decodes through the legacy fallback, not as binary
        try put("a", Data("x\n".utf8) + Data([0xE8])); try put("b", Data("x\n".utf8) + Data([0xE8]))
        if case .text(let d) = try await Self.prepare(t) { #expect(d.changeCount == 0) } else { Issue.record("expected text") }
    }

    @Test("V14-AC-14 task cancellation throws CancellationError")
    func cancel() async throws {
        let big = Data(repeating: 0, count: 4 * FolderCompare.chunkSize)
        let t = try TempDir(); try big.write(to: t.path("a")); try big.write(to: t.path("b"))
        let rd = CountingChunkReader()
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await Self.prepare(t, reader: rd); return false } catch is CancellationError { return true } catch { return false }
        }
        #expect(await task.value && rd.count == 0)
    }

    static func entry(_ name: String, dir: Bool = false) -> Entry {
        Entry(url: URL(fileURLWithPath: "/p/\(name)"), name: name, kind: dir ? .directory : .file, size: 1, modified: Date(),
              isHidden: false, isPackage: false, mark: FileMark(device: 0, inode: 0, size: 1, modified: Date()))
    }

    @Test("V14-AC-15 targets: two marked in the active pane, else one marked in each pane, else the cursor files; bad choices throw")
    func targets() throws {
        typealias P = CompareTargets.Pane
        let (a, b, c, d) = (Self.entry("a"), Self.entry("b"), Self.entry("c"), Self.entry("d"))
        let two = try CompareTargets.resolve(active: P(marked: [a, b], cursor: c), other: P(marked: [d], cursor: d), activeIsLeft: false)
        #expect(two.left.lastPathComponent == "a" && two.right.lastPathComponent == "b")
        let one = try CompareTargets.resolve(active: P(marked: [a], cursor: c), other: P(marked: [d], cursor: d), activeIsLeft: false)
        #expect(one.left.lastPathComponent == "d" && one.right.lastPathComponent == "a")       // screen order: left pane first
        let cur = try CompareTargets.resolve(active: P(marked: [], cursor: c), other: P(marked: [], cursor: d), activeIsLeft: true)
        #expect(cur.left.lastPathComponent == "c" && cur.right.lastPathComponent == "d")
        for (x, y) in [(P(marked: [a, b, c], cursor: nil), P(marked: [], cursor: d)),
                       (P(marked: [], cursor: Self.entry("dir", dir: true)), P(marked: [], cursor: d)),
                       (P(marked: [], cursor: Self.entry("..", dir: true)), P(marked: [], cursor: d)),
                       (P(marked: [], cursor: c), P(marked: [], cursor: nil)),
                       (P(marked: [a, Self.entry("dir", dir: true)], cursor: nil), P(marked: [], cursor: nil))] {
            #expect(throws: CoreError.self) { _ = try CompareTargets.resolve(active: x, other: y, activeIsLeft: true) }
        }
        #expect(CoreError.compareTargets("x").localizationKey == "error.compareTargets")
    }
}
