import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct JournalUndoTests {
    func journal(_ t: TempDir) throws -> Journal { try Journal(directory: t.path("j")) }
    func exec(_ t: TempDir, _ j: Journal?) -> (Executor, FolderTrash) {
        let tr = FolderTrash(root: t.url); return (Executor(trash: tr, journal: j), tr)
    }
    func run(_ p: OperationPlan, _ e: Executor) async { _ = await e.run(p) { _ in } }

    @Test("M2-AC-12 journal: one line per effect plus start/end; reopen reads all; malformed skipped; prune to 1000")
    func journalFile() async throws {
        let t = try TempDir.make(["a.txt": .file("A"), "dst": .folder])
        let j = try journal(t); let (e, _) = exec(t, j)
        await run(try Planner().copy([t.path("a.txt")], into: t.path("dst"), policy: .skip), e)
        let lines = try String(contentsOf: t.path("j/journal.jsonl"), encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 3)                                   // start, 1 effect, end
        let again = try journal(t)
        let recs = await again.records()
        #expect(recs.count == 1 && recs[0].kind == .copy && recs[0].effects.count == 1 && recs[0].status == .completed)
        let h = try FileHandle(forWritingTo: t.path("j/journal.jsonl")); try h.seekToEnd()
        try h.write(contentsOf: Data("not json\n{\"op\":\"x\"}\n".utf8)); try h.close()
        let third = try journal(t)
        let bad = await third.malformedLines, n = await third.records().count
        #expect(bad == 2 && n == 1)
        for _ in 0..<1_005 {
            await third.beginUndo(id: UUID(), of: UUID(), items: [])
        }
        let pruned = try journal(t)
        let count = await pruned.records().count
        #expect(count == 1_000)
    }

    @Test("M2-AC-12 torn last line does not swallow the next operation")
    func tornLine() async throws {
        let t = try TempDir.make(["a.txt": .file("A"), "dst": .folder, "j/journal.jsonl": .file("{\"op\":\"trunc")])
        let j = try journal(t); let (e, _) = exec(t, j)
        await run(try Planner().copy([t.path("a.txt")], into: t.path("dst"), policy: .skip), e)
        let again = try journal(t)
        let recs = await again.records()
        #expect(recs.count == 1 && recs[0].kind == .copy && recs[0].status == .completed)
        #expect(await again.malformedLines == 1)
        #expect(UndoPlanner().latestUndoable(in: recs) != nil)
    }

    @Test("M2-AC-13 undo copy trashes created items; changed items are refused")
    func undoCopy() async throws {
        let t = try TempDir.make(["a.txt": .file("A"), "dst": .folder])
        let j = try journal(t); let (e, _) = exec(t, j)
        await run(try Planner().copy([t.path("a.txt")], into: t.path("dst"), policy: .skip), e)
        let rec = try #require(UndoPlanner().latestUndoable(in: await j.records()))
        try? "changed!".write(to: t.path("dst/a.txt"), atomically: true, encoding: .utf8)
        let all = await j.records()
        #expect(throws: CoreError.self) { try UndoPlanner().plan(undo: rec, all: all) }
        do { _ = try UndoPlanner().plan(undo: rec, all: all) } catch { #expect(error == .changedSince(t.path("dst/a.txt").path)) }
    }

    @Test("M2-AC-13/14 undo move goes back; second undo refused; undo itself not undoable; order and report")
    func undoMove() async throws {
        let t = try TempDir.make(["a.txt": .file("A"), "dst": .folder])
        let j = try journal(t); let (e, tr) = exec(t, j)
        await run(try Planner().move([t.path("a.txt")], into: t.path("dst"), policy: .skip), e)
        #expect(!t.exists("a.txt") && t.exists("dst/a.txt"))
        var all = await j.records()
        let plan = try UndoPlanner().plan(undo: all[0], all: all)
        let rep = await UndoExecutor(trash: tr, journal: j).run(plan)
        #expect(rep.completed && t.exists("a.txt") && !t.exists("dst/a.txt"))
        all = await j.records()
        #expect(all.count == 2 && all[1].kind == .undo && all[1].undoOf == all[0].id)
        #expect(throws: CoreError.alreadyUndone(t.path("a.txt").path)) { try UndoPlanner().plan(undo: all[0], all: all) }
        #expect(throws: CoreError.self) { try UndoPlanner().plan(undo: all[1], all: all) }
        #expect(UndoPlanner().latestUndoable(in: all) == nil)
    }

    @Test("M2-AC-13 undo trash restores; occupied original and missing trash are refused")
    func undoTrash() async throws {
        let t = try TempDir.make(["a.txt": .file("A")])
        let j = try journal(t); let (e, tr) = exec(t, j)
        await run(try Planner().trash([t.path("a.txt")]), e)
        let all = await j.records()
        try "new".write(to: t.path("a.txt"), atomically: true, encoding: .utf8)
        #expect(throws: CoreError.originalOccupied(t.path("a.txt").path)) { try UndoPlanner().plan(undo: all[0], all: all) }
        try FileManager.default.removeItem(at: t.path("a.txt"))
        let trashed = tr.dir.appendingPathComponent("a.txt")
        try FileManager.default.moveItem(at: trashed, to: t.path("elsewhere"))
        #expect(throws: CoreError.missingInTrash(trashed.path)) { try UndoPlanner().plan(undo: all[0], all: all) }
        try FileManager.default.moveItem(at: t.path("elsewhere"), to: trashed)
        let rep = await UndoExecutor(trash: tr, journal: j).run(try UndoPlanner().plan(undo: all[0], all: all))
        #expect(rep.completed && t.read("a.txt") == "A")
    }

    @Test("M2-AC-13 undo replace: trashes replacing file, restores the replaced one")
    func undoReplace() async throws {
        let t = try TempDir.make(["src/a.txt": .file("NEW", modified: tNew), "dst/a.txt": .file("OLD", modified: tOld)])
        let j = try journal(t); let (e, tr) = exec(t, j)
        await run(try Planner().copy([t.path("src/a.txt")], into: t.path("dst"), policy: .replaceAll), e)
        #expect(t.read("dst/a.txt") == "NEW")
        let all = await j.records()
        let rep = await UndoExecutor(trash: tr, journal: j).run(try UndoPlanner().plan(undo: all[0], all: all))
        #expect(rep.completed && t.read("dst/a.txt") == "OLD" && t.read("src/a.txt") == "NEW")
    }

    @Test("M2-AC-13 undo new folder: trash if empty, refuse when it got content")
    func undoNewFolder() async throws {
        let t = try TempDir.make(["p": .folder])
        let j = try journal(t); let (e, tr) = exec(t, j)
        await run(try Planner().newFolder(in: t.path("p"), name: "n"), e)
        let all = await j.records()
        try "x".write(to: t.path("p/n/f"), atomically: true, encoding: .utf8)
        let plan = try UndoPlanner().plan(undo: all[0], all: all)
        let rep = await UndoExecutor(trash: tr, journal: j).run(plan)     // re-check at execution time
        #expect(!rep.completed && rep.error == .changedSince(t.path("p/n").path) && rep.done.isEmpty && rep.notDone.count == 1)
        try FileManager.default.removeItem(at: t.path("p/n/f"))
        let rep2 = await UndoExecutor(trash: tr, journal: j).run(try UndoPlanner().plan(undo: all[0], all: await j.records().filter { $0.kind != .undo }))
        #expect(rep2.completed && !t.exists("p/n"))
    }

    @Test("M2-AC-14 execution stops at the first failing step and reports done/not-done")
    func stopsAtFirstFailure() async throws {
        let t = try TempDir.make(["a": .file("A"), "b": .file("B")])
        let j = try journal(t); let (e, tr) = exec(t, j)
        await run(try Planner().trash([t.path("a"), t.path("b")]), e)
        let all = await j.records()
        let plan = try UndoPlanner().plan(undo: all[0], all: all)
        try "squatter".write(to: t.path("b"), atomically: true, encoding: .utf8)   // appears after planning
        let rep = await UndoExecutor(trash: tr, journal: j).run(plan)
        #expect(rep.done.count == 1 && rep.notDone.count == 1 && rep.error == .originalOccupied(t.path("b").path) && t.read("a") == "A")
    }
}
