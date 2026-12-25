import Testing
import Foundation
@testable import KryCommanderCore

/// Counts and records chunk reads; `onRead` lets a test cancel in the middle.
final class CountingReader: ChunkReader, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var reads: [(String, Int64)] = []
    var onRead: (@Sendable (Int) -> Void)?
    var count: Int { lock.withLock { reads.count } }
    var offsets: [Int64] { lock.withLock { reads.map(\.1) } }
    func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
        let n = lock.withLock { reads.append((url.path, offset)); return reads.count }
        onRead?(n)
        return try FileChunkReader().read(url, offset: offset, length: length)
    }
}

@Suite struct FolderSyncTests {
    func compare(_ t: TempDir, _ o: CompareOptions = CompareOptions(), reader: any ChunkReader = FileChunkReader()) async throws -> CompareResult {
        try await FolderCompare.compare(left: t.path("L"), right: t.path("R"), options: o, isPlaceholder: { _ in false }, reader: reader)
    }
    func status(_ r: CompareResult) -> [String: CompareStatus] { Dictionary(uniqueKeysWithValues: r.rows.map { ($0.relativePath, $0.status) }) }

    @Test("V13-AC-40 size+date: equal within 2 s, different beyond; ignore date compares size only; one-sided rows; file vs folder is a typeConflict")
    func basic() async throws {
        let t = try TempDir.make([
            "L/same": .file("abc", modified: tOld), "R/same": .file("abc", modified: tOld.addingTimeInterval(2)),
            "L/late": .file("abc", modified: tOld), "R/late": .file("abc", modified: tOld.addingTimeInterval(3)),
            "L/size": .file("abc", modified: tOld), "R/size": .file("abcd", modified: tOld),
            "L/lonly": .file("x"), "R/ronly": .file("y"),
            "L/clash": .file("f"), "R/clash/inner": .file("g"),
        ])
        var r = try await compare(t)
        #expect(status(r) == ["same": .equal, "late": .different, "size": .different, "lonly": .leftOnly, "ronly": .rightOnly, "clash": .typeConflict])
        var o = CompareOptions(); o.ignoreDate = true
        r = try await compare(t, o)
        #expect(status(r)["late"] == .equal && status(r)["size"] == .different)
        // Equal 2.0 s is inside, 2.0 s + a bit is not.
        try FileManager.default.setAttributes([.modificationDate: tOld.addingTimeInterval(2.5)], ofItemAtPath: t.path("R/same").path)
        #expect(status(try await compare(t))["same"] == .different)
        // Symlinks: same target equal, different target typeConflict, never followed.
        let s = try TempDir.make(["L/a": .symlink("/x"), "R/a": .symlink("/x"), "L/b": .symlink("/x"), "R/b": .symlink("/y")])
        #expect(status(try await compare(s)) == ["a": .equal, "b": .typeConflict])
    }

    @Test("V13-AC-41 subfolders off: top level only; on: recursion, one-sided folder = one row with subtree totals; hidden only with includeHidden")
    func recursion() async throws {
        let t = try TempDir.make([
            "L/d/a": .file("1"), "R/d/a": .file("1"), "L/d/b": .file("22"), "L/only/x": .file("333"), "L/only/sub/y": .file("4444"),
            "L/.hid": .file("h"), "R/top": .file("t"), "L/top": .file("t"),
        ])
        var o = CompareOptions(); o.recursive = false
        let flat = try await compare(t, o)
        #expect(Set(flat.rows.map(\.relativePath)) == ["only", "top"])
        let deep = try await compare(t)
        #expect(status(deep)["d/a"] != nil && status(deep)["d/b"] == .leftOnly && status(deep)["d"] == nil)
        let only = try #require(deep.rows.first { $0.relativePath == "only" })
        #expect(only.status == .leftOnly && only.left?.kind == .directory && only.left?.items == 2 && only.left?.size == 3 + 4)
        #expect(!deep.rows.contains { $0.relativePath.contains("only/") } && status(deep)[".hid"] == nil)
        o = CompareOptions(); o.includeHidden = true
        #expect(status(try await compare(t, o))[".hid"] == .leftOnly)
    }

    @Test("V13-AC-41 a 100-level deep tree on both sides is walked iteratively (the walk has no recursion to overflow)")
    func deep() async throws {
        let t = try TempDir.make(["R/": .folder, "L/": .folder])
        var path = ""
        for i in 0..<100 { path += "d\(i)/" }
        try t.add("L/" + path + "f", .file("left"))
        try t.add("R/" + path + "f", .file("rightt"))
        let r = try await compare(t)
        #expect(r.rows.count == 1 && r.rows[0].status == .different && r.rows[0].relativePath == path + "f")
    }

    @Test("V13-AC-42 filter *.jpg;*.png limits compared files; folders are always traversed")
    func filter() async throws {
        let t = try TempDir.make(["L/a.jpg": .file("1"), "L/b.txt": .file("2"), "L/sub/c.PNG": .file("3"), "L/sub/d.md": .file("4"), "R/sub/": .folder,
                                  "R/only.md": .file("5"), "R/only.jpg": .file("6")])
        var o = CompareOptions(); o.filter = "*.jpg;*.png"
        #expect(Set(try await compare(t, o).rows.map(\.relativePath)) == ["a.jpg", "sub/c.PNG", "only.jpg"])   // right-only only.md, left-only b.txt / d.md: no row
        o.filter = "(("
        _ = try await compare(t, o)   // "((" is a valid literal glob: no match, not an error
        o.filter = ";;"
        await #expect(throws: CoreError.invalidContent(";;")) { _ = try await compare(t, o) }
    }

    @Test("V13-AC-40 names equal only after case/Unicode folding are one skip-only row, never a copy or trash; e vs é stay apart")
    func foldedNames() async throws {
        let t = try TempDir.make(["L/A.txt": .file("LEFT", modified: tOld), "R/a.txt": .file("RIGHT-NEWER"),
                                  "L/e\u{301}.txt": .file("1"), "R/\u{e9}.txt": .file("2"),
                                  "L/f.txt": .file("3"), "R/\u{e9}x.txt": .file("4")])
        var r = try await compare(t)
        #expect(r.rows.filter { $0.status == .typeConflict }.count == 2 && r.rows.count == 4)   // + f.txt left-only, éx.txt right-only
        for mode in SyncMode.allCases {
            r.setMode(mode)
            for row in r.rows where row.status == .typeConflict { #expect(r.direction(of: row) == .skip) }
            let named = try SyncPlanner.plans(r).flatMap { $0.topLevel.map { $0.source.lastPathComponent } }
            #expect(Set(named).isDisjoint(with: ["A.txt", "a.txt", "e\u{301}.txt", "\u{e9}.txt"]))
        }
    }

    @Test("V13-AC-43 content mode: reads only equal-size pairs, stops at the first differing chunk, cancel throws and returns nothing")
    func content() async throws {
        let big = FolderCompare.chunkSize * 4
        let t = try TempDir.make(["L/size": .file("ab"), "R/size": .file("abc"),
                                  "L/eq": .bytes(big), "R/eq": .bytes(big)])
        var data = Data(repeating: 7, count: big); data[0] = 9      // differs in the FIRST chunk
        try data.write(to: t.path("R/diff")); try Data(repeating: 7, count: big).write(to: t.path("L/diff"))
        var o = CompareOptions(); o.byContent = true
        let c = CountingReader()
        let r = try await compare(t, o, reader: c)
        #expect(status(r) == ["size": .different, "eq": .equal, "diff": .different])
        // eq: 4 chunks x 2 files = 8 reads; diff: 1 chunk x 2 = 2 reads; size: 0.
        #expect(c.count == 10)
        // Cancel in the middle: CancellationError, no result.
        let c2 = CountingReader()
        let task = Task { try await compare(t, o, reader: c2) }
        c2.onRead = { n in if n == 3 { task.cancel() } }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(c2.count < 10)
    }

    @Test("V13-AC-44 default directions: update both newer to older, missing copied, equal =, nothing trashed; mirrors")
    func defaults() async throws {
        let t = try TempDir.make(["L/new": .file("n", modified: tNew), "R/new": .file("nn", modified: tOld),
                                  "L/old": .file("o", modified: tOld), "R/old": .file("oo", modified: tNew),
                                  "L/lo": .file("1"), "R/ro": .file("2"), "L/eq": .file("e", modified: tOld), "R/eq": .file("e", modified: tOld)])
        var r = try await compare(t)
        func dirs() -> [String: SyncDirection] { Dictionary(uniqueKeysWithValues: r.rows.map { ($0.relativePath, r.direction(of: $0)) }) }
        #expect(dirs() == ["new": .toRight, "old": .toLeft, "lo": .toRight, "ro": .toLeft, "eq": .equal])
        r.setMode(.mirrorLeftToRight)
        #expect(dirs() == ["new": .toRight, "old": .toRight, "lo": .toRight, "ro": .trash, "eq": .equal])
        r.setMode(.mirrorRightToLeft)
        #expect(dirs() == ["new": .toLeft, "old": .toLeft, "lo": .trash, "ro": .toLeft, "eq": .equal])
    }

    @Test("V13-AC-45 only valid choices are offered; an invalid override is refused; a mode change drops overrides")
    func allowed() async throws {
        let t = try TempDir.make(["L/lo": .file("1"), "R/ro": .file("2"), "L/d": .file("a", modified: tOld), "R/d": .file("bb"), "L/c": .file("f"), "R/c/x": .file("g")])
        var r = try await compare(t)
        let row = { (n: String) in r.rows.first { $0.relativePath == n }! }
        #expect(SyncPlanner.allowedDirections(row("lo"), mode: .updateBoth) == [.toRight, .skip])
        #expect(SyncPlanner.allowedDirections(row("lo"), mode: .mirrorRightToLeft) == [.toRight, .trash, .skip])
        #expect(SyncPlanner.allowedDirections(row("lo"), mode: .mirrorLeftToRight) == [.toRight, .skip])
        #expect(SyncPlanner.allowedDirections(row("ro"), mode: .mirrorLeftToRight) == [.toLeft, .trash, .skip])
        #expect(SyncPlanner.allowedDirections(row("d"), mode: .updateBoth) == [.toRight, .toLeft, .skip])
        #expect(SyncPlanner.allowedDirections(row("c"), mode: .mirrorLeftToRight) == [.skip])
        #expect(throws: CoreError.self) { try r.setDirection(.toLeft, for: "lo") }
        #expect(throws: CoreError.self) { try r.setDirection(.trash, for: "lo") }
        #expect(throws: CoreError.self) { try r.setDirection(.toRight, for: "c") }
        #expect(throws: CoreError.notFound("zz")) { try r.setDirection(.skip, for: "zz") }
        try r.setDirection(.skip, for: "lo"); try r.setDirection(.toLeft, for: "d")
        #expect(r.direction(of: row("lo")) == .skip && r.direction(of: row("d")) == .toLeft)
        r.setMode(.mirrorLeftToRight)
        #expect(r.direction(of: row("lo")) == .toRight)
    }

    @Test("V13-AC-46 the four show filters hide and show rows; hidden rows are not applied but keep their direction")
    func visible() async throws {
        let t = try TempDir.make(["L/eq": .file("e", modified: tOld), "R/eq": .file("e", modified: tOld), "L/df": .file("a", modified: tOld), "R/df": .file("bb"),
                                  "L/lo": .file("1"), "R/ro": .file("2")])
        var r = try await compare(t)
        func ids(_ s: CompareShow) -> Set<String> { Set(r.visibleRows(show: s).map(\.relativePath)) }
        #expect(ids(.equal) == ["eq"] && ids(.different) == ["df"] && ids(.leftOnly) == ["lo"] && ids(.rightOnly) == ["ro"])
        #expect(ids(.all) == ["eq", "df", "lo", "ro"] && ids([]) == [])
        try r.setDirection(.skip, for: "lo")
        r.show = [.different]
        let plans = try SyncPlanner.plans(r)
        #expect(plans.count == 1 && plans[0].topLevel.map { $0.source.lastPathComponent } == ["df"])   // lo / ro are hidden
        #expect(r.direction(of: r.rows.first { $0.relativePath == "lo" }!) == .skip)
        r.show = []
        #expect(throws: CoreError.noOp) { try SyncPlanner.plans(r) }
    }

    @Test("V13-AC-47 up to three plans with nested destinations, replacements as .replace, review totals, nothing to do -> noOp")
    func plansShape() async throws {
        let t = try TempDir.make(["L/sub/new": .file("12345"), "R/sub/": .folder, "L/dir/a": .file("a"), "L/dir/b": .file("bb"),
                                  "L/rep": .file("new!", modified: tNew), "R/rep": .file("old", modified: tOld),
                                  "R/extra": .file("zz")])
        var r = try await compare(t)
        r.setMode(.mirrorLeftToRight)
        let plans = try SyncPlanner.plans(r)
        #expect(plans.map(\.kind) == [.copy, .trash] && plans.count == 2)
        let copy = plans[0]
        #expect(copy.destinationFolder == t.path("R"))
        let byName = Dictionary(uniqueKeysWithValues: copy.topLevel.map { ($0.source.lastPathComponent, $0) })
        #expect(byName["new"]?.destination == t.path("R/sub/new") && byName["dir"]?.destination == t.path("R/dir"))
        #expect(byName["dir"]?.items == 2 && byName["dir"]?.bytes == 3)
        if case .replace(let m)? = byName["rep"]?.resolution { #expect(m.size == 3) } else { Issue.record("rep should replace") }
        #expect(copy.totals.items == 4 && copy.totals.bytes == 5 + 3 + 4)
        #expect(plans[1].topLevel.map(\.source) == [t.path("R/extra")])
        // Update both on a bidirectional case gives copy -> and copy <- plans.
        let u = try TempDir.make(["L/l": .file("1"), "R/r": .file("2")])
        let both = try SyncPlanner.plans(try await compare(u))
        #expect(both.map(\.kind) == [.copy, .copy] && both[0].topLevel[0].destination == u.path("R/l") && both[1].topLevel[0].destination == u.path("L/r"))
        let same = try TempDir.make(["L/x": .file("1", modified: tOld), "R/x": .file("1", modified: tOld)])
        #expect(throws: CoreError.noOp) { try SyncPlanner.plans(try compareSync(same)) }
    }

    func compareSync(_ t: TempDir) throws -> CompareResult {
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        Task { box.value = try? await compare(t); sem.signal() }
        sem.wait()
        return try #require(box.value)
    }

    @Test("V13-AC-48 end to end: Update both gives the union with the newest versions; Mirror L->R makes R equal to L; batch undo restores both trees")
    func endToEnd() async throws {
        for mirror in [false, true] {
            let t = try TempDir.make(["L/new": .file("NEW", modified: tNew), "R/new": .file("old", modified: tOld),
                                      "L/old": .file("o", modified: tOld), "R/old": .file("OLDER-BUT-NEWER", modified: tNew),
                                      "L/dir/a": .file("a"), "R/dir/z": .file("z"), "L/only": .file("L"), "R/extra/deep": .file("e")])
            let before = snapshot(t)
            var r = try await compare(t)
            if mirror { r.setMode(.mirrorLeftToRight) }
            let plans = try SyncPlanner.plans(r)
            let journal = try Journal(directory: t.path("journal"))
            let q = JobQueue()
            let trash = FolderTrash(root: t.path("tr"))
            let id = await q.enqueue(batch: plans, title: "sync", trash: trash, journal: journal)
            await q.waitUntilIdle()
            let s = try #require(await q.current().first { $0.id == id })
            #expect(s.state == .completed && !s.hasFailures)
            if mirror {
                #expect(snapshot(t, "L") == snapshot(t, "R", as: "L") && !t.exists("R/extra") && !t.exists("R/dir/z"))
                #expect(t.read("R/old") == "o" && t.read("R/new") == "NEW")
            } else {
                #expect(t.read("L/new") == "NEW" && t.read("R/new") == "NEW" && t.read("L/old") == "OLDER-BUT-NEWER" && t.read("R/old") == "OLDER-BUT-NEWER")
                #expect(t.exists("L/dir/z") && t.exists("R/dir/a") && t.exists("L/extra/deep") && t.exists("R/only"))
                #expect(plans.allSatisfy { $0.kind != .trash })           // update never deletes
            }
            let recs = await journal.records()
            let batch = try #require(recs.first?.batchID)
            let undo = try UndoPlanner().plan(undoBatch: batch, all: recs)
            for p in undo { #expect(await UndoExecutor(trash: trash, journal: journal).run(p).completed) }
            #expect(snapshot(t) == before)
        }
    }

    /// name -> content for every file below L and R (marks of the replaced files come back from the trash with their mtime).
    func snapshot(_ t: TempDir, _ side: String? = nil, as alias: String? = nil) -> [String: String] {
        var out: [String: String] = [:]
        for s in side.map({ [$0] }) ?? ["L", "R"] {
            let root = t.path(s)
            for n in (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? [] {
                var d: ObjCBool = false
                FileManager.default.fileExists(atPath: root.appendingPathComponent(n).path, isDirectory: &d)
                out[(alias ?? s) + "/" + n] = d.boolValue ? "<dir>" : (try? String(contentsOf: root.appendingPathComponent(n), encoding: .utf8)) ?? ""
            }
        }
        return out
    }

    @Test("V13-AC-49 opendiff argv has two separate paths; available only for two text files and when the tool exists")
    func externalDiff() throws {
        let t = try TempDir.make(["a.txt": .file("x"), "b.txt": .file("y"), "c.bin": .bytes(10), "d.swift": .file("let x = 1")])
        #expect(ExternalDiff.command(left: t.path("a.txt"), right: t.path("b.txt")) == ["/usr/bin/opendiff", t.path("a.txt").path, t.path("b.txt").path])
        let yes: (String) -> Bool = { $0 == "/usr/bin/opendiff" }
        #expect(ExternalDiff.isAvailable(left: t.path("a.txt"), right: t.path("d.swift"), toolExists: yes))
        #expect(!ExternalDiff.isAvailable(left: t.path("a.txt"), right: t.path("b.txt"), toolExists: { _ in false }))
        #expect(!ExternalDiff.isAvailable(left: t.path("a.txt"), right: t.path("c.bin"), toolExists: yes))
        try Data([0x61, 0, 0x62]).write(to: t.path("nul.txt"))
        #expect(!ExternalDiff.isAvailable(left: t.path("nul.txt"), right: t.path("a.txt"), toolExists: yes))
        #expect(!ExternalDiff.isAvailable(left: t.path("a.txt"), right: t.path("d.bin2"), toolExists: yes))
    }
}

final class ResultBox: @unchecked Sendable {   // lock-guarded hand-off between a thread and a task
    private let lock = NSLock()
    private var v: CompareResult?
    private var finished = false
    var value: CompareResult? { get { lock.withLock { v } } set { lock.withLock { v = newValue; finished = true } } }
    var done: Bool { lock.withLock { finished } }
}

extension FolderSyncTests {
    @Test("V13-AC-40 e.txt and é.txt are different names, not a folded pair")
    func diacriticsApart() async throws {
        let t = try TempDir.make(["L/e.txt": .file("1"), "R/\u{e9}.txt": .file("2")])
        #expect(status(try await compare(t)) == ["e.txt": .leftOnly, "\u{e9}.txt": .rightOnly])
    }
}
