import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct PlannerTests {
    let planner = Planner()

    @Test("M1-AC-10 copy plan lists top-level items with counts/bytes; execute copies, keeps sources and mtimes")
    func copyPlanAndRun() async throws {
        let t = try TempDir.make(["src/f.txt": .file("hello", modified: tOld), "src/tree/a": .bytes(10, modified: tMid),
                                  "src/tree/sub/b": .bytes(20, modified: tNew), "dst/": .folder])
        let plan = try planner.copy([t.path("src/f.txt"), t.path("src/tree")], into: t.path("dst"), policy: .skip)
        #expect(plan.topLevel.count == 2)
        #expect(plan.topLevel[0].items == 1 && plan.topLevel[0].bytes == 5)
        #expect(plan.topLevel[1].items == 2 && plan.topLevel[1].bytes == 30)
        #expect(plan.totals == Totals(items: 3, bytes: 35))
        let out = await Executor(trash: FolderTrash(root: t.url)).run(plan) { _ in }
        #expect(out.status == .completed)
        #expect(t.read("dst/f.txt") == "hello" && t.exists("dst/tree/sub/b"))
        #expect(t.exists("src/tree/a") && t.exists("src/f.txt"))
        #expect(t.mtime("dst/f.txt") == tOld && t.mtime("dst/tree/a") == tMid && t.mtime("dst/tree/sub/b") == tNew)
    }

    @Test("M1-AC-11 refusals: into itself/descendant, same-parent move, missing source, dedupe")
    func refusals() throws {
        let t = try TempDir.make(["d/inner/": .folder, "d/f": .file("x"), "other/": .folder])
        #expect(throws: CoreError.destinationInsideSource(t.path("d").path)) {
            try planner.copy([t.path("d")], into: t.path("d"), policy: .skip)
        }
        #expect(throws: CoreError.destinationInsideSource(t.path("d").path)) {
            try planner.move([t.path("d")], into: t.path("d/inner"), policy: .skip)
        }
        #expect(throws: CoreError.noOp) { try planner.move([t.path("d/f")], into: t.path("d"), policy: .skip) }
        #expect(throws: CoreError.notFound(t.path("ghost").path)) {
            try planner.copy([t.path("ghost")], into: t.path("other"), policy: .skip)
        }
        let p = try planner.copy([t.path("d"), t.path("d/f"), t.path("d")], into: t.path("other"), policy: .skip)
        #expect(p.topLevel.map(\.source) == [t.path("d")])
    }

    @Test("M1-AC-14 plan is a value: new policy = new id; executor stops on changed source, item untouched")
    func changedSince() async throws {
        let t = try TempDir.make(["s/a": .file("one"), "s/b": .file("two"), "dst/": .folder])
        let p1 = try planner.copy([t.path("s/a"), t.path("s/b")], into: t.path("dst"), policy: .skip)
        let p2 = try planner.replan(p1, policy: .keepBoth)
        #expect(p1.id != p2.id && p1.policy == .skip && p2.policy == .keepBoth)
        try "changed!".write(to: t.path("s/b"), atomically: true, encoding: .utf8)
        let out = await Executor(trash: FolderTrash(root: t.url)).run(p1) { _ in }
        #expect(out.status == .completed && out.failures.first?.error == .changedSinceReview(t.path("s/b").path))
        #expect(t.exists("dst/a") && !t.exists("dst/b"))
    }

    @Test("M1-AC-14 changed conflicting destination also stops the item")
    func changedDestination() async throws {
        let t = try TempDir.make(["s/a": .file("new", modified: tNew), "dst/a": .file("old", modified: tOld)])
        let p = try planner.copy([t.path("s/a")], into: t.path("dst"), policy: .replaceOlder)
        try "tampered".write(to: t.path("dst/a"), atomically: true, encoding: .utf8)
        let tr = FolderTrash(root: t.url)
        let out = await Executor(trash: tr).run(p) { _ in }
        #expect(out.failures.first?.error == .changedSinceReview(t.path("dst/a").path) && tr.calls.isEmpty)
        #expect(t.read("dst/a") == "tampered")
    }

    @Test("M1-AC-15 same-volume move renames (inode kept)")
    func moveSame() async throws {
        let t = try TempDir.make(["s/f": .file("x"), "s/tree/a": .file("y"), "dst/": .folder])
        let inode = try FileMark.of(t.path("s/f")).inode, dinode = try FileMark.of(t.path("s/tree")).inode
        let p = try planner.move([t.path("s/f"), t.path("s/tree")], into: t.path("dst"), policy: .skip)
        #expect(p.strategy == .rename)
        let tr = FolderTrash(root: t.url)
        let out = await Executor(trash: tr).run(p) { _ in }
        #expect(out.status == .completed && tr.calls.isEmpty)
        let (fi, di) = (try FileMark.of(t.path("dst/f")).inode, try FileMark.of(t.path("dst/tree")).inode)
        #expect(fi == inode && di == dinode)
        #expect(!t.exists("s/f") && !t.exists("s/tree"))
    }

    @Test("M1-AC-15 cross-volume move copies, verifies, sends source to Trash")
    func moveCross() async throws {
        let t = try TempDir.make(["s/f": .file("x", modified: tOld), "s/tree/a": .file("y"), "dst/": .folder])
        let pl = Planner(volumes: FakeVolumes(other: [t.path("dst").path]))
        let p = try pl.move([t.path("s/f"), t.path("s/tree")], into: t.path("dst"), policy: .skip)
        #expect(p.strategy == .copyVerifyTrash)
        let tr = FolderTrash(root: t.url)
        let out = await Executor(trash: tr).run(p) { _ in }
        #expect(out.status == .completed && t.read("dst/f") == "x" && t.exists("dst/tree/a"))
        #expect(!t.exists("s/f") && t.exists(".Trash/f") && t.exists(".Trash/tree/a"))
        #expect(Set(out.trashed.map(\.path)) == [t.path("s/f").path, t.path("s/tree").path])
    }

    @Test("V13 carry-over: a failed source Trash after a cross-volume move retries only the Trash, never the copy")
    func moveCrossTrashRetry() async throws {
        let t = try TempDir.make(["s/f": .file("x"), "dst/": .folder])
        let pl = Planner(volumes: FakeVolumes(other: [t.path("dst").path]))
        let p = try pl.move([t.path("s/f")], into: t.path("dst"), policy: .skip)
        let q = JobQueue()
        let id = await q.enqueue(.plan(p, title: "m", trash: FlakyTrash(inner: FolderTrash(root: t.url)), journal: nil))
        await q.waitUntilIdle()
        let failed = try #require(await q.current().first { $0.id == id })
        let f = try #require(failed.failures.first)
        #expect(f.trashOnly?.map(\.source) == [t.path("s/f")] && t.exists("s/f") && t.exists("dst/f"))
        let again = try #require(await q.retry(id))
        await q.waitUntilIdle()
        let s2 = try #require(await q.current().first { $0.id == again })
        // A repeated copy would fail on the existing destination: a clean completion proves only the Trash ran.
        #expect(s2.state == .completed && !s2.hasFailures && !t.exists("s/f") && t.read("dst/f") == "x")
    }

    @Test("M1-AC-15 cross-volume move: Trash failure keeps the source and reports it")
    func moveCrossTrashFails() async throws {
        let t = try TempDir.make(["s/f": .file("x"), "dst/": .folder])
        let pl = Planner(volumes: FakeVolumes(other: [t.path("dst").path]))
        let p = try pl.move([t.path("s/f")], into: t.path("dst"), policy: .skip)
        let out = await Executor(trash: FolderTrash(root: t.url, failing: [t.path("s/f").path])).run(p) { _ in }
        #expect(out.status == .completed && out.failures.count == 1 && out.kept == [t.path("s/f")])
        #expect(t.exists("s/f") && t.exists("dst/f"))
    }

    @Test("M1-AC-16 rename through the planner; case-only rename works; invalid/duplicate refused")
    func rename() async throws {
        let t = try TempDir.make(["a.txt": .file("x"), "b.txt": .file("y")])
        let ex = Executor(trash: FolderTrash(root: t.url))
        #expect(throws: CoreError.alreadyExists("b.txt")) { try planner.rename(t.path("a.txt"), to: "b.txt") }
        #expect(throws: CoreError.invalidName("x/y")) { try planner.rename(t.path("a.txt"), to: "x/y") }
        #expect((await ex.run(try planner.rename(t.path("a.txt"), to: "c.txt")) { _ in }).status == .completed)
        #expect(t.read("c.txt") == "x" && !t.exists("a.txt"))
        let out = await ex.run(try planner.rename(t.path("c.txt"), to: "C.txt")) { _ in }
        #expect(out.status == .completed && t.names().contains("C.txt") && !t.names().contains("c.txt"))
    }

    @Test("M1-AC-17 new folder creates exactly one empty folder; existing name fails and changes nothing")
    func newFolder() async throws {
        let t = try TempDir.make(["exists/": .folder, "exists/keep": .file("k")])
        let ex = Executor(trash: FolderTrash(root: t.url))
        #expect((await ex.run(try planner.newFolder(in: t.url, name: "fresh")) { _ in }).status == .completed)
        #expect(t.names("fresh").isEmpty)
        #expect(throws: CoreError.alreadyExists("exists")) { try planner.newFolder(in: t.url, name: "exists") }
        #expect(throws: CoreError.invalidName("")) { try planner.newFolder(in: t.url, name: "") }
        #expect(t.names("exists") == ["keep"])
        // Racing creation: executor refuses to touch an existing folder.
        let p = try planner.newFolder(in: t.url, name: "race")
        try FileManager.default.createDirectory(at: t.path("race"), withIntermediateDirectories: false)
        try "k".write(to: t.path("race/f"), atomically: true, encoding: .utf8)
        let out = await ex.run(p) { _ in }
        #expect(out.status == .failed && t.exists("race/f"))
    }

    @Test("M1-AC-18 clone runs as a copy plan with the computed name")
    func clone() async throws {
        let t = try TempDir.make(["report v1.docx": .file("doc", modified: tOld), "notes.txt": .file("n"), "tree/a": .file("a")])
        let ex = Executor(trash: FolderTrash(root: t.url))
        let p = try planner.clone(t.path("report v1.docx"), as: nil)
        #expect(p.kind == .clone && p.topLevel[0].destination.lastPathComponent == "report v2.docx")
        #expect((await ex.run(p) { _ in }).status == .completed && t.read("report v2.docx") == "doc")
        _ = await ex.run(try planner.clone(t.path("notes.txt"), as: nil)) { _ in }
        _ = await ex.run(try planner.clone(t.path("notes.txt"), as: nil)) { _ in }
        _ = await ex.run(try planner.clone(t.path("tree"), as: nil)) { _ in }
        #expect(t.exists("notes copy.txt") && t.exists("notes copy 2.txt") && t.exists("tree copy/a"))
    }

    @Test("M1-AC-19 trash plan lists exact paths; executor passes exactly those, records mapping; failure keeps item")
    func trash() async throws {
        let t = try TempDir.make(["a": .file("1"), "d/x": .file("22"), "keep": .file("k")])
        let p = try planner.trash([t.path("a"), t.path("d"), t.path("d/x")])
        #expect(p.topLevel.map(\.source) == [t.path("a"), t.path("d")] && p.totals == Totals(items: 2, bytes: 3))
        let tr = FolderTrash(root: t.url)
        let out = await Executor(trash: tr).run(p) { _ in }
        #expect(out.status == .completed && out.trashed.map(\.path) == [t.path("a").path, t.path("d").path])
        #expect(tr.calls.flatMap { $0 }.map(\.path) == [t.path("a").path, t.path("d").path])
        #expect(!t.exists("a") && !t.exists("d") && t.exists("keep") && t.exists(".Trash/d/x"))

        let t2 = try TempDir.make(["a": .file("1")])
        let bad = await Executor(trash: FolderTrash(root: t2.url, failing: [t2.path("a").path]))
            .run(try planner.trash([t2.path("a")])) { _ in }
        #expect(bad.status == .completed && bad.failures.count == 1 && bad.kept == [t2.path("a")] && t2.exists("a"))
    }

    @Test("M1-AC-19 Core never calls removeItem")
    func noRemoveItem() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/KryCommanderCore")
        let files = try #require(FileManager.default.enumerator(atPath: dir.path)).compactMap { $0 as? String }
            .filter { $0.hasSuffix(".swift") }
        #expect(!files.isEmpty)
        for f in files {
            let s = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
            #expect(!s.contains("removeItem"), "\(f) must not call removeItem")
        }
    }

    @Test("M1-AC-20 progress is monotonic, final equals totals; eta from observed rate; cancel stops before next file")
    func progress() async throws {
        let t = try TempDir.make(["s/a": .bytes(10), "s/b": .bytes(30), "s/c": .bytes(60), "dst/": .folder])
        let p = try planner.copy([t.path("s/a"), t.path("s/b"), t.path("s/c")], into: t.path("dst"), policy: .skip)
        let log = ProgressLog()
        let out = await Executor(trash: FolderTrash(root: t.url), clock: SteppingClock()).run(p, progress: log.callback)
        let snaps = log.all
        #expect(out.status == .completed && snaps.count >= 4)
        #expect(zip(snaps, snaps.dropFirst()).allSatisfy { $0.doneItems <= $1.doneItems && $0.doneBytes <= $1.doneBytes })
        #expect(snaps.last?.doneItems == 3 && snaps.last?.doneBytes == 100 && snaps.last?.totalBytes == 100)
        let start = Date(timeIntervalSince1970: 100)
        let s = OperationProgress(doneItems: 1, totalItems: 4, doneBytes: 25, totalBytes: 100, started: start)
        #expect(s.eta(now: start.addingTimeInterval(10)) == 30)
        #expect(OperationProgress(totalItems: 1, totalBytes: 1, started: start).eta(now: start.addingTimeInterval(5)) == nil)

        let t2 = try TempDir.make((0..<200).reduce(into: ["dst/": Fixture.folder]) { $0["s/f\($1)"] = .bytes(10) })
        let p2 = try planner.copy([t2.path("s")], into: t2.path("dst"), policy: .skip)
        // Cancel from inside the progress callback (runs on the executor's task) once 5 files are done:
        // only the per-file check inside the group can stop it.
        let task = Task {
            await Executor(trash: FolderTrash(root: t2.url)).run(p2) { pr in
                if pr.doneItems >= 5 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let c = await task.value
        let copied = t2.names("dst/s").count
        #expect(c.status == .cancelled)
        #expect(copied >= 5 && copied < 200)
        #expect(c.created.map(\.path).contains(t2.path("dst/s").path))
        #expect(c.partial.map(\.path) == [t2.path("dst/s").path])
    }

    @Test("Planner resolves a symlinked destination folder; copy into link->src is destinationInsideSource")
    func symlinkDestination() async throws {
        let t = try TempDir.make(["s/a": .file("1"), "real/": .folder, "link": .symlink("real"), "srclink": .symlink("s")])
        let p = try planner.copy([t.path("s/a")], into: t.path("link"), policy: .skip)
        let out = await Executor(trash: FolderTrash(root: t.url)).run(p) { _ in }
        #expect(out.status == .completed && t.exists("real/a"))
        #expect(throws: CoreError.destinationInsideSource(t.path("s").resolvingSymlinksInPath().path)) {
            try planner.copy([t.path("s")], into: t.path("srclink"), policy: .skip)
        }
    }

    @Test("Trash continues after a failure and reports every failed item in kept")
    func trashContinues() async throws {
        let t = try TempDir.make(["a": .file("1"), "b": .file("2"), "c": .file("3")])
        let out = await Executor(trash: FolderTrash(root: t.url, failing: [t.path("a").path]))
            .run(try planner.trash([t.path("a"), t.path("b"), t.path("c")])) { _ in }
        #expect(out.status == .completed && out.failures.count == 1 && out.kept == [t.path("a")] && out.trashed == [t.path("b"), t.path("c")])
    }
}

/// Fails the first call, then delegates.
final class FlakyTrash: Trash, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var failed = false
    let inner: FolderTrash
    init(inner: FolderTrash) { self.inner = inner }
    func trash(_ urls: [URL]) async throws -> [URL: URL] {
        if lock.withLock({ defer { failed = true }; return !failed }) { throw CocoaError(.fileWriteNoPermission) }
        return try await inner.trash(urls)
    }
}
