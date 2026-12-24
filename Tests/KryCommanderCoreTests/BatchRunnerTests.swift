import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct BatchRunnerTests {
    struct Env {
        let t: TempDir, root: URL, trash: FolderTrash, journal: Journal, runner: BatchRunner
        func mark(_ rel: String) -> FileMark { try! FileMark.of(root.appendingPathComponent(rel)) }
        func src(_ rel: String) -> URL { root.appendingPathComponent(rel) }
    }
    static func env() async throws -> Env {
        let t = try TempDir.make(["root/a.txt": .file("A"), "root/b.txt": .file("B"), "root/c.txt": .file("C"), "root/dir/": .folder, "elsewhere/": .folder])
        let root = t.path("root").resolvingSymlinksInPath()
        let trash = FolderTrash(root: t.path("elsewhere"))
        let journal = try Journal(directory: t.path("journal"))
        return Env(t: t, root: root, trash: trash, journal: journal, runner: BatchRunner(roots: [root], trash: trash, journal: journal))
    }
    func step(_ id: Int, _ k: ProposalStep.Kind, _ e: Env, src: String? = nil, folder: URL? = nil, name: String? = nil) -> ProposalStep {
        ProposalStep(id: id, kind: k, ref: nil, source: src.map(e.src), sourceMark: src.map(e.mark),
                     folder: folder.map { .existing($0) }, name: name, plannedPath: nil)
    }

    @Test("M4-AC-08 runs every step through the planner, journals them under one batch id, reports done")
    func happy() async throws {
        let e = try await Self.env()
        let steps = [step(0, .newFolder, e, folder: e.root, name: "Arch"),
                     step(1, .move, e, src: "a.txt", folder: e.src("Arch")),
                     step(2, .rename, e, src: "b.txt", name: "beta.txt"),
                     step(3, .trash, e, src: "c.txt")]
        let r = await e.runner.run(steps)
        #expect(r.completed && r.steps.map(\.id) == [0, 1, 2, 3])
        #expect(e.t.exists("root/Arch/a.txt") && e.t.exists("root/beta.txt") && !e.t.exists("root/c.txt") && !e.t.exists("root/b.txt"))
        let recs = await e.journal.records().filter { $0.batchID == r.batchID }
        #expect(recs.count == 4 && recs.map(\.kind) == [.newFolder, .move, .rename, .trash] && recs.allSatisfy { $0.status == .completed })
        #expect(e.trash.calls.count == 1)
    }

    @Test("M4-AC-08 precheck refuses the whole batch with no effects: changed mark, taken name, missing folder, outside root")
    func precheck() async throws {
        let e = try await Self.env()
        let ok = step(0, .rename, e, src: "a.txt", name: "a2.txt")
        func untouched() -> Bool { e.t.exists("root/a.txt") && !e.t.exists("root/a2.txt") }
        var r = await e.runner.run([ok, step(1, .rename, e, src: "b.txt", name: "c.txt")])             // c.txt exists
        #expect(r.precheck == .alreadyExists(e.src("c.txt").path) && r.steps.allSatisfy { $0.status == .notRun } && untouched())
        try "changed!".write(to: e.src("b.txt"), atomically: false, encoding: .utf8)
        r = await e.runner.run([ok, step(1, .trash, e, src: "c.txt"), ProposalStep(id: 2, kind: .trash, ref: nil, source: e.src("b.txt"), sourceMark: FileMark.none, folder: nil, name: nil, plannedPath: nil)])
        #expect(r.precheck == .changedSinceReview(e.src("b.txt").path) && untouched() && e.t.exists("root/c.txt"))
        r = await e.runner.run([ok, step(1, .move, e, src: "c.txt", folder: e.src("nope"))])
        #expect(r.precheck != nil && untouched())
        r = await e.runner.run([ok, step(1, .move, e, src: "c.txt", folder: e.t.path("elsewhere"))])                // outside root
        #expect(r.precheck == .permissionDenied(e.t.path("elsewhere").resolvingSymlinksInPath().path) && untouched() && e.trash.calls.isEmpty)
        #expect(await e.journal.records().isEmpty)
    }

    @Test("M4-AC-08 stops at the first failure: earlier steps done, the failing one failed, the rest notRun")
    func stops() async throws {
        let e = try await Self.env()
        let steps = [step(0, .rename, e, src: "a.txt", name: "a2.txt"), step(1, .rename, e, src: "b.txt", name: "b2.txt"), step(2, .rename, e, src: "c.txt", name: "c2.txt")]
        // b.txt vanishes after the precheck would have passed: delete between planning and executing via a racing trash double
        let failing = FolderTrash(root: e.t.path("elsewhere"), failing: [e.src("b.txt").path])
        let runner = BatchRunner(roots: [e.root], trash: failing, journal: e.journal)
        let steps2 = [steps[0], step(1, .trash, e, src: "b.txt"), steps[2]]
        let r = await runner.run(steps2)
        #expect(r.steps.map(\.status).count == 3 && r.steps[0].status == .done && r.steps[2].status == .notRun)
        if case .failed = r.steps[1].status {} else { Issue.record("expected failed, got \(r.steps[1].status)") }
        #expect(e.t.exists("root/a2.txt") && e.t.exists("root/c.txt") && e.t.exists("root/b.txt") && !r.completed)
    }

    @Test("M4-AC-08 cancellation marks the rest cancelled/notRun without touching them")
    func cancelled() async throws {
        let e = try await Self.env()
        let steps = [step(0, .rename, e, src: "a.txt", name: "a2.txt"), step(1, .rename, e, src: "b.txt", name: "b2.txt")]
        let task = Task { () -> BatchReport in
            while !Task.isCancelled { await Task.yield() }
            return await e.runner.run(steps)
        }
        task.cancel()
        let r = await task.value
        #expect(r.steps.map(\.status) == [.cancelled, .notRun] && e.t.exists("root/a.txt") && e.t.exists("root/b.txt"))
    }

    @Test("M4-AC-08 batch undo builds one plan per step, newest first, and restores everything; second undo is refused")
    func undoBatch() async throws {
        let e = try await Self.env()
        let steps = [step(0, .newFolder, e, folder: e.root, name: "Arch"), step(1, .move, e, src: "a.txt", folder: e.src("Arch")),
                     step(2, .rename, e, src: "b.txt", name: "beta.txt"), step(3, .trash, e, src: "c.txt")]
        let r = await e.runner.run(steps)
        #expect(r.completed)
        let all = await e.journal.records()
        let plans = try UndoPlanner().plan(undoBatch: r.batchID, all: all)
        #expect(plans.count == 4 && plans.map { p in all.first { $0.id == p.undoOf }!.kind } == [.trash, .rename, .move, .newFolder])
        let reports = await UndoExecutor(trash: e.trash, journal: e.journal).run(batch: plans)
        #expect(reports.count == 4 && reports.allSatisfy(\.completed))
        #expect(e.t.names("root") == ["a.txt", "b.txt", "c.txt", "dir"])
        #expect(e.t.read("root/a.txt") == "A" && e.t.read("root/c.txt") == "C")
        let afterUndo = await e.journal.records()
        #expect(throws: CoreError.self) { try UndoPlanner().plan(undoBatch: r.batchID, all: afterUndo) }
        #expect(throws: CoreError.self) { try UndoPlanner().plan(undoBatch: UUID(), all: all) }
    }

    @Test("M4-AC-08 undoing one step of a batch leaves the others; batch undo then handles the remainder")
    func undoOne() async throws {
        let e = try await Self.env()
        let r = await e.runner.run([step(0, .rename, e, src: "a.txt", name: "a2.txt"), step(1, .rename, e, src: "b.txt", name: "b2.txt")])
        let all = await e.journal.records()
        let last = try #require(all.last { $0.batchID == r.batchID })
        let one = try UndoPlanner().plan(undo: last, all: all)
        #expect(await UndoExecutor(trash: e.trash, journal: e.journal).run(one).completed)
        #expect(e.t.exists("root/b.txt") && e.t.exists("root/a2.txt"))
        let rest = try UndoPlanner().plan(undoBatch: r.batchID, all: await e.journal.records())
        #expect(rest.count == 1)
    }

    @Test("M4-AC-08 batch ids survive a journal reload; old journal lines without a batch still load")
    func reload() async throws {
        let e = try await Self.env()
        let r = await e.runner.run([step(0, .rename, e, src: "a.txt", name: "a2.txt")])
        let again = try Journal(directory: e.t.path("journal"))
        #expect(await again.records().first?.batchID == r.batchID)
        let dir = e.t.path("old"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID().uuidString
        try "{\"op\":\"\(id)\",\"start\":{\"kind\":\"rename\",\"date\":0,\"items\":[\"/x\"]}}\n".write(to: dir.appendingPathComponent("journal.jsonl"), atomically: true, encoding: .utf8)
        let old = try Journal(directory: dir)
        let oldRecs = await old.records()
        #expect(oldRecs.count == 1 && oldRecs.first?.batchID == nil)
    }
}

@Suite struct UsageModeTests {
    @Test("M4 carry-over: usage log files are 0600 and the directory 0700 (they now hold AI prompts)")
    func perms() async throws {
        let t = try TempDir()
        let dir = t.url.appendingPathComponent("usage")
        let w = UsageLogWriter(directory: dir)
        await w.log(.aiPrompt("secret plan"))
        func mode(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        #expect(mode(dir) == 0o700)
        let file = try #require(try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasSuffix(".jsonl") })
        #expect(mode(dir.appendingPathComponent(file)) == 0o600)
    }
}

@Suite struct UsageModeExistingTests {
    @Test("M4 QA: an existing 0644 usage day file is tightened to 0600 on append")
    func tightens() async throws {
        let t = try TempDir()
        let dir = t.url.appendingPathComponent("usage")
        let w = UsageLogWriter(directory: dir)
        await w.log(.aiPrompt("one"))
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasSuffix(".jsonl") })
        let file = dir.appendingPathComponent(name)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await w.log(.aiPrompt("two"))
        let mode = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }
}

@Suite struct ProposalGateTests {
    @Test("a second Run click is refused until the batch has finished")
    func gate() {
        var g = ProposalGate()
        let ok = g.begin(); #expect(ok)
        let again = g.begin(); #expect(!again)   // double click
        g.finish()
        let ok2 = g.begin(); #expect(ok2)
    }
}
