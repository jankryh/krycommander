import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15DuplicateTests {
    final class NameLog: ChunkReader, @unchecked Sendable {
        private let lock = NSLock(); private var names = Set<String>()
        var opened: [String] { lock.withLock { names.sorted() } }
        func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
            lock.withLock { _ = names.insert(url.lastPathComponent) }
            return try FileChunkReader().read(url, offset: offset, length: length)
        }
    }
    static let big = String(repeating: "A", count: 128 * 1024)
    static func scan(_ t: TempDir, _ spec: DuplicateSpec = DuplicateSpec(), reader: any ChunkReader = FileChunkReader(),
                     isPlaceholder: @escaping @Sendable (URL) -> Bool = { _ in false }, shouldStop: @escaping () -> Bool = { false },
                     progress: @escaping (DuplicateProgress) -> Void = { _ in }) throws -> DuplicateScanResult {
        try DuplicateFinder.scan(root: t.url, spec: spec, provider: PortableDigestProvider(), reader: reader, isPlaceholder: isPlaceholder, shouldStop: shouldStop, progress: progress)
    }
    static func names(_ r: DuplicateScanResult, _ t: TempDir) -> [[String]] {
        r.groups.groups.map { $0.files.map { String($0.url.path.dropFirst(t.url.path.count + 1)) } }
    }

    @Test("V15-AC-27 exact duplicates only; a unique size is never opened; empty files and symlinks are never grouped")
    func exact() throws {
        let t = try TempDir.make(["a.txt": .file("same"), "sub/b.txt": .file("same"), "c.txt": .file("sama"), "d.txt": .file("unique size!"),
                                  "e1": .file(""), "e2": .file(""), "link": .symlink("a.txt")])
        let reader = NameLog()
        let r = try Self.scan(t, reader: reader)
        #expect(Self.names(r, t) == [["a.txt", "sub/b.txt"]])
        #expect(r.groups.groups[0].size == 4 && r.groups.reclaimable == 4)
        #expect(reader.opened == ["a.txt", "b.txt", "c.txt"], "only the three size-4 files are read; unique size, empty files and the symlink never")
        #expect(try Self.scan(t, DuplicateSpec()).groups.groups.count == 1)
        var withEmpty = DuplicateSpec(); withEmpty.minSize = 0
        #expect(try Self.scan(t, withEmpty).groups.groups.contains { $0.size == 0 })
    }

    @Test("V15-AC-27 same size, different first 64 KiB: read for 64 KiB only; equal prefixes get a full hash")
    func prefixStage() throws {
        let tail = String(repeating: "B", count: 64 * 1024)
        let t = try TempDir.make(["x1": .file("X" + Self.big), "x2": .file("Y" + Self.big), "p1": .file(Self.big + tail), "p2": .file(Self.big + tail),
                                  "p3": .file(Self.big + String(repeating: "C", count: 64 * 1024))])
        final class Log: ChunkReader, @unchecked Sendable {
            private let lock = NSLock(); private var log: [String: Int64] = [:]
            func bytes(_ n: String) -> Int64 { lock.withLock { log[n] ?? 0 } }
            func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
                let d = try FileChunkReader().read(url, offset: offset, length: length)
                lock.withLock { log[url.lastPathComponent, default: 0] += Int64(d.count) }
                return d
            }
        }
        let log = Log()
        let r = try Self.scan(t, reader: log)
        #expect(Self.names(r, t) == [["p1", "p2"]])
        #expect(log.bytes("x1") == 64 * 1024 && log.bytes("x2") == 64 * 1024, "different prefix: 64 KiB and no more")
        #expect(log.bytes("p1") == 256 * 1024 && log.bytes("p3") == 256 * 1024, "equal prefix: prefix stage plus the full hash")
    }

    @Test("V15-AC-27 hard links collapse to one file; a copy of it is still a duplicate")
    func hardLinks() throws {
        let t = try TempDir.make(["a": .file("content"), "c": .file("content")])
        try FileManager.default.linkItem(at: t.path("a"), to: t.path("b"))
        let only = try TempDir.make(["a": .file("content")])
        try FileManager.default.linkItem(at: only.path("a"), to: only.path("b"))
        #expect(try Self.scan(only).groups.groups.isEmpty, "two names of one inode are one file, not duplicates")
        let r = try Self.scan(t)
        #expect(r.groups.groups.count == 1 && r.groups.groups[0].files.count == 2, "the link pair counts once, the independent copy once")
        let marked = try r.groups.markAllBut(.newest)
        #expect(marked.count == 1)
    }

    @Test("V15-AC-27 placeholders are skipped and counted, never read; hidden files follow the setting")
    func placeholders() throws {
        let t = try TempDir.make(["a": .file("same"), "b": .file("same"), "cloud": .file("same"), ".hid": .file("same"), ".x.pdf.icloud": .file("same"),
                                  "big1": .file(Self.big), "big2": .file(Self.big), "bigcloud": .file(Self.big)])
        let log = NameLog()
        let r = try Self.scan(t, reader: log, isPlaceholder: { $0.lastPathComponent.hasSuffix("cloud") })
        #expect(Self.names(r, t) == [["big1", "big2"], ["a", "b"]] && r.skipped == 3)    // `cloud`, `bigcloud` and the legacy stub; `.hid` is hidden
        #expect(!log.opened.contains("cloud") && !log.opened.contains("bigcloud"), "a placeholder is never opened, whatever its size")
        var hidden = DuplicateSpec(); hidden.includeHidden = true
        let r2 = try Self.scan(t, hidden, isPlaceholder: { $0.lastPathComponent.hasSuffix("cloud") })
        #expect(Self.names(r2, t) == [["big1", "big2"], [".hid", "a", "b"]])
    }

    @Test("V15-AC-28 sameName splits a content group by folded name; name filter; subfolders off")
    func spec() throws {
        let t = try TempDir.make(["Foto.JPG": .file("pic"), "d/foto.jpg": .file("pic"), "d/other.jpg": .file("pic"), "notes.txt": .file("pic")])
        #expect(Self.names(try Self.scan(t), t) == [["Foto.JPG", "d/foto.jpg", "d/other.jpg", "notes.txt"]])
        var s = DuplicateSpec(); s.sameName = true
        #expect(Self.names(try Self.scan(t, s), t) == [["Foto.JPG", "d/foto.jpg"]])
        var f = DuplicateSpec(); f.nameFilter = "*.jpg"
        #expect(Self.names(try Self.scan(t, f), t) == [["Foto.JPG", "d/foto.jpg", "d/other.jpg"]])
        var flat = DuplicateSpec(); flat.recursive = false
        #expect(Self.names(try Self.scan(t, flat), t) == [["Foto.JPG", "notes.txt"]])
    }

    @Test("V15-AC-28 shouldStop throws CancellationError; the walk limit truncates; progress reports walked files and hashed bytes of the candidates")
    func limitsAndProgress() throws {
        let t = try TempDir.make(["a": .file("same"), "b": .file("same"), "c": .file("same"), "d": .file("other")])
        var polls = 0
        #expect(throws: CancellationError.self) { _ = try Self.scan(t, shouldStop: { polls += 1; return polls > 3 }) }
        var s = DuplicateSpec(); s.walkLimit = 2
        let r = try Self.scan(t, s)
        #expect(r.truncated && r.groups.groups.count == 1 && r.groups.groups[0].files.count == 2)
        final class Last: @unchecked Sendable { var p = DuplicateProgress() }
        let last = Last()
        _ = try Self.scan(t, progress: { last.p = $0 })
        #expect(last.p.filesWalked == 4 && last.p.bytesTotal == 12 && last.p.bytesHashed == 12)
    }

    static func groups(_ t: TempDir, dates: [String: Date]) throws -> DuplicateGroups {
        let t2 = t
        for (n, d) in dates { try FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: t2.path(n).path) }
        return try Self.scan(t2).groups
    }

    @Test("V15-AC-29 markAllBut keeps exactly one per group (newest / oldest, tie: first by path); reclaimable = size x (count - kept)")
    func marking() throws {
        let t = try TempDir.make(["a": .file("12345"), "b": .file("12345"), "c": .file("12345"), "x": .file("zz"), "y": .file("zz")])
        let g = try Self.groups(t, dates: ["a": tOld, "b": tNew, "c": tMid, "x": tMid, "y": tMid])
        #expect(g.groups.count == 2 && g.reclaimable == 5 * 2 + 2)
        let keepNew = try g.markAllBut(.newest), keepOld = try g.markAllBut(.oldest)
        #expect(keepNew == Set(["a", "c", "y"].map { t.path($0) }), "b is newest; the x / y tie keeps the first path, x")
        #expect(keepOld == Set(["b", "c", "y"].map { t.path($0) }), "a is oldest")
        #expect(g.reclaimable(marked: keepNew) == 5 * 2 + 2)
        for m in [keepNew, keepOld] { for grp in g.groups { #expect(grp.files.contains { !m.contains($0.url) }, "never a whole group") } }
    }

    @Test("V15-AC-29 a selection that empties a group is refused in validate, trashPlan and the mark helper")
    func neverWholeGroup() throws {
        let t = try TempDir.make(["a": .file("same"), "b": .file("same"), "x": .file("zz"), "y": .file("zz")])
        let g = try Self.scan(t).groups
        let all = Set(["a", "b"].map { t.path($0) })
        #expect(throws: CoreError.self) { try g.validate(marked: all) }
        #expect(throws: CoreError.self) { _ = try g.trashPlan(marked: all, planner: Planner()) }
        do { _ = try g.trashPlan(marked: all, planner: Planner()) } catch { #expect(error == .wouldDeleteAllCopies("a")) }
        #expect(throws: CoreError.self) { _ = try g.mark(keeping: { _ in nil }) }      // the helper itself refuses when no file is kept
        #expect(throws: CoreError.self) { _ = try g.trashPlan(marked: [t.path("a"), t.path("b"), t.path("x")], planner: Planner()) }
        _ = try g.trashPlan(marked: [t.path("a"), t.path("x")], planner: Planner())
    }

    @Test("V15-AC-29 the plan is a normal Trash plan with the scan's marks: a changed file fails as an item, the others go to the Trash, undo restores")
    func trashAndUndo() async throws {
        let t = try TempDir.make(["a": .file("same"), "b": .file("same"), "c": .file("same"), "j": .folder])
        let g = try Self.scan(t).groups
        let marked: Set<URL> = [t.path("b"), t.path("c")]
        let plan = try g.trashPlan(marked: marked, planner: Planner())
        #expect(plan.kind == .trash && plan.topLevel.count == 2 && plan.totals.items == 2 && plan.totals.bytes == 8)
        try "changed after the scan".write(to: t.path("c"), atomically: true, encoding: .utf8)
        let j = try Journal(directory: t.path("j")), tr = FolderTrash(root: t.url)
        let out = await Executor(trash: tr, journal: j).run(plan) { _ in }
        #expect(out.failures.map(\.error) == [.changedSinceReview(t.path("c").path)])
        #expect(t.exists("a") && !t.exists("b") && t.exists("c"))
        let all = await j.records(), rec = try #require(UndoPlanner().latestUndoable(in: all))
        let rep = await UndoExecutor(trash: tr, journal: j).run(try UndoPlanner().plan(undo: rec, all: all))
        #expect(rep.completed && t.read("b") == "same")
    }
}
