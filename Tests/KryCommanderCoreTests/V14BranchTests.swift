import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14BranchTests {
    static func tree() throws -> TempDir {
        try TempDir.make(["top.txt": .file("T"), "sub/a.txt": .file("A1"), "other/a.txt": .file("A2"),
                          "other/deep/z.txt": .file("Z"), ".hid/h.txt": .file("H"), ".dot": .file("D"),
                          "Pkg.app/Contents/x": .file("X"), "empty/": .folder])
    }

    @Test("V14-AC-32 files only with relativeDir, sorted by path; packages are items; hidden per flag; symlinked folders not entered")
    func listing() throws {
        let t = try Self.tree()
        try t.add("link", .symlink(t.path("sub").path))
        let r = try BranchListing.list(root: t.url, showHidden: false)
        #expect(r.entries.map(\.id) == ["Pkg.app", "link", "other/a.txt", "other/deep/z.txt", "sub/a.txt", "top.txt"])
        #expect(r.entries.first { $0.name == "z.txt" }?.relativeDir == "other/deep")
        #expect(r.entries.first { $0.name == "link" }?.kind == .symlink && r.truncated == nil && r.unreadable == 0)
        let h = try BranchListing.list(root: t.url, showHidden: true)
        #expect(h.entries.map(\.id).contains(".hid/h.txt") && h.entries.map(\.id).contains(".dot"))
    }

    @Test("V14-AC-32 an unreadable subfolder is skipped and counted; a symlink loop is not followed")
    func unreadableAndLoop() throws {
        let t = try Self.tree()
        try t.add("loop", .symlink(t.url.path))                      // points at the root
        let locked = t.path("locked"); try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try "x".write(to: locked.appendingPathComponent("f"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let r = try BranchListing.list(root: t.url, showHidden: false)
        #expect(r.entries.count == (getuid() == 0 ? 7 : 6) && r.entries.contains { $0.name == "loop" })   // root also reads locked/
        if getuid() != 0 { #expect(r.unreadable == 1) }              // root can read it
    }

    @Test("V14-AC-33 depth and item limits cut the result and say why; shouldStop throws CancellationError; a deep chain is iterative")
    func limits() throws {
        let t = try Self.tree()
        let d = try BranchListing.list(root: t.url, showHidden: false, limits: BranchLimits(depth: 1, items: 100))
        #expect(d.truncated == .depth && !d.entries.map(\.id).contains("other/deep/z.txt") && d.entries.map(\.id).contains("sub/a.txt"))
        let i = try BranchListing.list(root: t.url, showHidden: false, limits: BranchLimits(depth: 16, items: 3))
        #expect(i.truncated == .items && i.entries.count == 3)
        let ok = try BranchListing.list(root: t.url, showHidden: false, limits: BranchLimits(depth: 16, items: 5))
        #expect(ok.truncated == nil && ok.entries.count == 5)
        var polls = 0
        #expect(throws: CancellationError.self) { try BranchListing.list(root: t.url, showHidden: false, shouldStop: { polls += 1; return polls > 2 }) }
        // 300 levels on a small stack: the walk keeps its own stack
        var deep = "d"; for _ in 0..<300 { deep += "/d" }
        let dt = try TempDir.make([deep + "/f.txt": .file("1")])
        let box = Box()
        let th = Thread { box.value = (try? BranchListing.list(root: dt.url, showHidden: false, limits: BranchLimits(depth: 1000, items: 10)))?.entries.count; box.done.signal() }
        th.stackSize = 512 * 1024; th.start(); box.done.wait()
        #expect(box.value == 1)
    }
    final class Box: @unchecked Sendable { var value: Int?; let done = DispatchSemaphore(value: 0) }

    func entries(_ t: TempDir, _ ids: [String]) throws -> [Entry] {
        let all = try BranchListing.list(root: t.url, showHidden: false).entries
        return ids.map { id in all.first { $0.id == id }! }
    }

    @Test("V14-AC-34 PaneState keys rows, cursor and marks by Entry.id; same names in different folders are separate; filter matches names")
    func paneState() throws {
        let t = try Self.tree()
        var s = PaneState(folder: t.url)
        s.load(try BranchListing.list(root: t.url, showHidden: false).entries)
        s.filter = "a.txt"
        #expect(s.visible.map(\.id).filter { $0.hasSuffix("a.txt") } == ["other/a.txt", "sub/a.txt"])
        #expect(s.cursorEntry?.id == "other/a.txt")
        s.toggleMark(advance: false)
        #expect(s.selection == ["other/a.txt"] && s.targets.map(\.id) == ["other/a.txt"])
        s.move(.down); s.toggleMark(advance: false)
        #expect(s.targets.map(\.id) == ["other/a.txt", "sub/a.txt"])
        s.toggleMark(row: s.visible.firstIndex { $0.id == "sub/a.txt" }!)
        #expect(s.selection == ["other/a.txt"])
    }

    @Test("V14-AC-35 batchRename across folders is one plan; clashes are per folder; undo restores every name")
    func rename() async throws {
        let t = try Self.tree()
        let e = try entries(t, ["other/a.txt", "sub/a.txt"])
        // same new name in two different folders is fine; per-folder clash with an untouched file is not
        let plan = try Planner().batchRename(e.map { ($0.url, "b.txt") })
        #expect(plan.kind == .batchRename && plan.topLevel.count == 2)
        try t.add("other/q.txt", .file("Q"))
        #expect(throws: CoreError.alreadyExists("b.txt")) { try Planner().batchRename([(e[0].url, "b.txt"), (t.path("other/q.txt"), "b.txt")]) }
        let items = e.map { RenameItem(url: $0.url, modified: $0.modified) }
        var spec = MultiRenameSpec(); spec.nameMask = "x"
        let rows = try MultiRename.preview(items: items, spec: spec, existing: [])
        #expect(rows.allSatisfy { $0.status == .ok } && MultiRename.canStart(rows))     // x.txt twice, but in two folders
        try t.add("sub/x.txt", .file("taken"))
        let clash = try MultiRename.preview(items: items, spec: spec, existing: [], existingIn: [t.path("sub").standardizedFileURL.path: ["a.txt", "x.txt"]])
        #expect(clash.map(\.status) == [.ok, .exists])
        let journal = try Journal(directory: t.path("journal"))
        let p2 = try Planner().batchRename(e.map { ($0.url, "c.txt") })
        let out = await Executor(trash: FolderTrash(root: t.url), journal: journal).run(p2) { _ in }
        #expect(out.status == .completed && t.read("other/c.txt") == "A2" && t.read("sub/c.txt") == "A1")
        let rec = try #require(await journal.records().last)
        let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
        #expect(await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(undo).completed)
        #expect(t.read("other/a.txt") == "A2" && t.read("sub/a.txt") == "A1" && !t.exists("sub/c.txt"))
    }

    @Test("V14-AC-36 copy and move recreate the relative subfolders; same names do not collide; undo restores")
    func copyMove() async throws {
        let t = try Self.tree()
        try t.add("dst/", .folder)
        let e = try entries(t, ["other/a.txt", "sub/a.txt", "other/deep/z.txt", "top.txt"])
        let plan = try Planner().copy(branch: e, into: t.path("dst"), policy: .stopOnConflict)
        #expect(plan.topLevel.count == 4)
        let journal = try Journal(directory: t.path("journal"))
        let out = await Executor(trash: FolderTrash(root: t.url), journal: journal).run(plan) { _ in }
        #expect(out.status == .completed)
        #expect(t.read("dst/sub/a.txt") == "A1" && t.read("dst/other/a.txt") == "A2" && t.read("dst/other/deep/z.txt") == "Z" && t.read("dst/top.txt") == "T")
        #expect(t.exists("sub/a.txt"))
        let rec = try #require(await journal.records().last)
        let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
        #expect(await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(undo).completed)
        #expect(!t.exists("dst/sub/a.txt") && !t.exists("dst/other") && t.names("dst").isEmpty)
        // second copy into an existing folder merges into it and keeps both-named files apart
        try t.add("dst/other/keep", .file("k"))
        let again = try Planner().copy(branch: e, into: t.path("dst"), policy: .stopOnConflict)
        #expect(await Executor(trash: FolderTrash(root: t.url)).run(again) { _ in }.status == .completed && t.exists("dst/other/keep") && t.read("dst/other/a.txt") == "A2")
        // move
        let t2 = try Self.tree(); try t2.add("dst/", .folder)
        let e2 = try entries(t2, ["other/a.txt", "sub/a.txt"])
        let mv = try Planner().move(branch: e2, into: t2.path("dst"), policy: .stopOnConflict)
        let j2 = try Journal(directory: t2.path("journal"))
        #expect(await Executor(trash: FolderTrash(root: t2.url), journal: j2).run(mv) { _ in }.status == .completed)
        #expect(t2.read("dst/sub/a.txt") == "A1" && t2.read("dst/other/a.txt") == "A2" && !t2.exists("sub/a.txt") && !t2.exists("other/a.txt"))
        let r2 = try #require(await j2.records().last)
        let u2 = try UndoPlanner().plan(undo: r2, all: await j2.records())
        #expect(await UndoExecutor(trash: FolderTrash(root: t2.url), journal: j2).run(u2).completed)
        #expect(t2.read("sub/a.txt") == "A1" && t2.read("other/a.txt") == "A2" && t2.names("dst").isEmpty)
    }
}

extension V14BranchTests {
    static func conflictTree() throws -> TempDir {
        try TempDir.make(["src/sub/a.txt": .file("A1"), "src/other/a.txt": .file("A2"), "dst/sub/a.txt": .file("OLD"), "dst/sub/keep": .file("k")])
    }

    @Test("V14-AC-36 replan of a branch plan keeps sub/ and other/ under every policy; a merge-only folder is no conflict")
    func replanKeepsStructure() throws {
        let t = try Self.conflictTree()
        let es = try BranchListing.list(root: t.path("src"), showHidden: false).entries
        let p = try Planner().copy(branch: es, into: t.path("dst"), policy: .skip)
        #expect(p.conflicts.map { $0.destination.lastPathComponent } == ["a.txt"])      // sub/ merge alone is not listed
        for pol in [ConflictPolicy.skip, .replaceOlder, .replaceAll, .keepBoth] {
            let r = try Planner().replan(p, policy: pol)
            #expect(r.isBranch && r.topLevel.map { $0.destination.deletingLastPathComponent().lastPathComponent }.sorted() == ["other", "sub"], "\(pol)")
        }
        #expect(try Planner().replan(try Planner().move(branch: es, into: t.path("dst"), policy: .skip), policy: .keepBoth).kind == .move)
    }

    @Test("V14-AC-36 a branch copy into existing files: skip keeps, keepBoth numbers, replaceAll trashes the old one; undo restores")
    func policiesExecute() async throws {
        for pol in [ConflictPolicy.skip, .keepBoth, .replaceAll] {
            let t = try Self.conflictTree()
            let es = try BranchListing.list(root: t.path("src"), showHidden: false).entries
            let plan = try Planner().replan(try Planner().copy(branch: es, into: t.path("dst"), policy: .skip), policy: pol)
            let journal = try Journal(directory: t.path("journal")), trash = FolderTrash(root: t.url)
            #expect(await Executor(trash: trash, journal: journal).run(plan) { _ in }.status == .completed)
            #expect(t.read("dst/other/a.txt") == "A2" && t.exists("dst/sub/keep"), "\(pol)")
            switch pol {
            case .skip: #expect(t.read("dst/sub/a.txt") == "OLD" && !t.exists("dst/sub/a 2.txt"))
            case .keepBoth: #expect(t.read("dst/sub/a.txt") == "OLD" && t.read("dst/sub/a 2.txt") == "A1" && !t.exists("dst/a.txt"))
            default: #expect(t.read("dst/sub/a.txt") == "A1" && trash.calls.flatMap { $0 }.map(\.lastPathComponent) == ["a.txt"])
            }
            let rec = try #require(await journal.records().last)
            let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
            #expect(await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(undo).completed)
            #expect(t.read("dst/sub/a.txt") == "OLD" && !t.exists("dst/other") && t.exists("dst/sub/keep"), "\(pol)")
        }
    }
}
