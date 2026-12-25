import Testing
import Foundation
@testable import KryCommanderCore

/// Copies like the default copier but calls a hook around each file; `stopAt` simulates a stop in the middle of that file.
final class FakeCopier: FileCopier, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var n = 0
    var onStart: (@Sendable (Int) -> Void)?
    var onDone: (@Sendable (Int) -> Void)?
    var stopAt: Int?
    var failAt: Int?
    var copied: Int { lock.withLock { n } }

    func copy(_ from: URL, to: URL, clone: Bool, progress: @Sendable (Int64) -> Bool) throws(CoreError) -> Bool {
        let i = lock.withLock { n += 1; return n }
        onStart?(i)
        if failAt == i { throw CoreError.io(path: to.path, message: "disk full") }
        guard progress(0) else { return false }
        if stopAt == i {
            try fs(to.path) { try Data("half".utf8).write(to: to) }
            return false
        }
        try fs(to.path) { try FileManager().copyItem(at: from, to: to) }
        _ = progress((try? FileInfo.read(to).mark.size) ?? 0)
        onDone?(i)
        return true
    }
}

/// Lets a test hold a job open until released (no sleeps).
actor Latch {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if open { return }; await withCheckedContinuation { waiters.append($0) } }
    func release() { open = true; waiters.forEach { $0.resume() }; waiters = [] }
}

func okJob(_ title: String, log: Log? = nil, hold: Latch? = nil, started: Latch? = nil) -> Job {
    Job(title: title) { _, _ in
        await log?.add("start " + title); await started?.release()
        await hold?.wait()
        await log?.add("end " + title)
        return Outcome(planID: UUID(), status: .completed)
    }
}
actor Log { var lines: [String] = []; func add(_ s: String) { lines.append(s) } }

@Suite struct QueueTests {
    let planner = Planner()

    func files(_ n: Int) throws -> (TempDir, [URL]) {
        var items: [String: Fixture] = ["dst/": .folder]
        for i in 0..<n { items["s/f\(i)"] = .file("data\(i)") }
        let t = try TempDir.make(items)
        return (t, (0..<n).map { t.path("s/f\($0)") })
    }

    @Test("V13-AC-03 jobs run one at a time in FIFO order: queued -> running -> completed")
    func fifo() async throws {
        let q = JobQueue(), log = Log(), hold = Latch(), started = Latch()
        let a = await q.enqueue(okJob("A", log: log, hold: hold, started: started))
        let b = await q.enqueue(okJob("B", log: log))
        await started.wait()
        var s = await q.current()
        #expect(s.first { $0.id == a }?.state == .running && s.first { $0.id == b }?.state == .queued)
        #expect(await log.lines == ["start A"])
        await hold.release(); await q.waitUntilIdle()
        #expect(await log.lines == ["start A", "end A", "start B", "end B"])
        s = await q.current()
        #expect(s.map(\.state) == [.completed, .completed] && s.map(\.title) == ["B", "A"])
    }

    @Test("V13-AC-04 a paused job records no further effects until resumed; queued jobs wait; a paused queued job does not start")
    func pauseResume() async throws {
        let (t, srcs) = try files(6)
        let plan = try planner.copy(srcs, into: t.path("dst"), policy: .skip)
        let gate = PauseGate(), copier = FakeCopier()
        copier.onDone = { if $0 == 2 { gate.pause() } }           // pause right after the 2nd file
        let task = Task { await Executor(trash: FolderTrash(root: t.url), copier: copier, gate: gate).run(plan) { _ in } }
        while !gate.isWaiting { await Task.yield() }
        #expect(copier.copied == 2 && t.names("dst").count == 2)     // the 3rd file is held at the checkpoint
        gate.resume()
        let out = await task.value
        #expect(out.status == .completed && t.names("dst").count == 6)

        // Queue level: pausing a queued job keeps it from starting; resume lets it go.
        let q = JobQueue(), log = Log(), hold = Latch(), started = Latch()
        await q.enqueue(okJob("A", log: log, hold: hold, started: started))
        let b = await q.enqueue(okJob("B", log: log))
        let c = await q.enqueue(okJob("C", log: log))
        await started.wait()
        await q.pause(b)
        await hold.release()
        // C may start only after A; B stays held.
        while await q.current().first(where: { $0.id == c })?.state != .completed { await Task.yield() }
        #expect(await log.lines == ["start A", "end A", "start C", "end C"])
        #expect(await q.current().first { $0.id == b }?.state == .paused)
        await q.resume(b); await q.waitUntilIdle()
        #expect(await log.lines.suffix(2) == ["start B", "end B"])
    }

    @Test("V13-AC-05 cancelling after 4 of 10 files: cancelled, journal start + 4 effects + end, undo covers exactly those files")
    func cancelMidJob() async throws {
        let (t, srcs) = try files(10)
        let plan = try planner.copy(srcs, into: t.path("dst"), policy: .skip)
        let journal = try Journal(directory: t.path("journal"))
        let copier = FakeCopier()
        let task = Task {
            copier.onDone = { if $0 == 4 { withUnsafeCurrentTask { $0?.cancel() } } }
            return await Executor(trash: FolderTrash(root: t.url), journal: journal, copier: copier).run(plan) { _ in }
        }
        let out = await task.value
        #expect(out.status == .cancelled)
        let rec = try #require(await journal.record(id: plan.id))
        #expect(rec.status == .cancelled && rec.effects.count == 4)
        let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
        let trashed = undo.steps.compactMap { s -> String? in if case .trash(let u, _) = s { u.lastPathComponent } else { nil } }
        #expect(Set(trashed) == ["f0", "f1", "f2", "f3"] && undo.steps.count == 4)
        #expect(t.names("dst") == ["f0", "f1", "f2", "f3"])
    }

    @Test("V13-AC-06 a copy stopped mid-file: half file goes to Trash, not journaled as created, listed as partial; move keeps the source")
    func halfWritten() async throws {
        let t = try TempDir.make(["s/a": .file("AAAA"), "s/b": .file("BBBB"), "dst/": .folder])
        let pl = Planner(volumes: FakeVolumes(other: [t.path("dst").path]))
        let plan = try pl.move([t.path("s/a"), t.path("s/b")], into: t.path("dst"), policy: .skip)
        let journal = try Journal(directory: t.path("journal"))
        let copier = FakeCopier(); copier.stopAt = 2
        let out = await Executor(trash: FolderTrash(root: t.url), journal: journal, copier: copier).run(plan) { _ in }
        #expect(out.status == .cancelled && out.partial == [t.path("dst/b")])
        #expect(!t.exists("dst/b") && t.exists(".Trash/b") && t.exists("s/b"))      // interrupted source stays
        let rec = try #require(await journal.record(id: plan.id))
        #expect(!rec.effects.contains { if case .created(let u, _) = $0 { u.lastPathComponent == "b" } else { false } })
        #expect(t.exists("dst/a") && !t.exists("s/a"))                               // finished group completed normally
    }

    @Test("V13-AC-07 cancelling a queued job ends it as cancelled without running or journaling")
    func cancelQueued() async throws {
        let q = JobQueue(), log = Log(), hold = Latch(), started = Latch()
        await q.enqueue(okJob("A", log: log, hold: hold, started: started))
        let b = await q.enqueue(okJob("B", log: log))
        await started.wait()
        await q.cancel(b)
        let st = await q.current().first { $0.id == b }
        #expect(st?.state == .cancelled && st?.outcome?.status == .cancelled)
        await hold.release(); await q.waitUntilIdle()
        #expect(await log.lines == ["start A", "end A"])
    }

    @Test("V13-AC-08 an item that changed since review fails alone; the job completes with failures; a move keeps that source")
    func perItemFailure() async throws {
        for move in [false, true] {
            let (t, srcs) = try files(3)
            let plan = move ? try planner.move(srcs, into: t.path("dst"), policy: .skip) : try planner.copy(srcs, into: t.path("dst"), policy: .skip)
            try "changed!".write(to: srcs[1], atomically: true, encoding: .utf8)
            let q = JobQueue()
            let id = await q.enqueue(.plan(plan, title: "t", trash: FolderTrash(root: t.url), journal: nil))
            await q.waitUntilIdle()
            let s = try #require(await q.current().first { $0.id == id })
            #expect(s.state == .completed && s.hasFailures)
            #expect(s.outcome?.failures == [ItemFailure(node: plan.topLevel[1], error: .changedSinceReview(srcs[1].path))])
            #expect(t.exists("dst/f0") && !t.exists("dst/f1") && t.exists("dst/f2"))
            #expect(move ? t.exists("s/f1") && !t.exists("s/f0") : true)
        }
    }

    @Test("V13-AC-09 retrying() holds only failed nodes, existing parent folders become merge; dismiss clears failures")
    func retry() async throws {
        let t = try TempDir.make(["s/tree/a": .file("A"), "s/tree/b": .file("B"), "s/other": .file("O"), "dst/": .folder])
        let plan = try planner.copy([t.path("s/tree"), t.path("s/other")], into: t.path("dst"), policy: .skip)
        let bMark = try FileMark.of(t.path("s/tree/b"))
        let q = JobQueue(), trash = FolderTrash(root: t.url), flaky = FakeCopier(); flaky.failAt = 2   // 2nd file copied = tree/b
        let id = await q.enqueue(.plan(plan, title: "t", trash: trash, journal: nil, copier: flaky))
        await q.waitUntilIdle()
        let s = try #require(await q.current().first { $0.id == id })
        #expect(s.failures.count == 1 && s.failures[0].node.source == t.path("s/tree/b"))
        #expect(t.exists("dst/other") && t.exists("dst/tree/a") && !t.exists("dst/tree/b"))
        let retry = plan.retrying(s.failures)
        #expect(retry.topLevel.count == 1 && retry.topLevel[0].source == t.path("s/tree") && retry.topLevel[0].items == 1)
        #expect(retry.nodes.first { $0.source == t.path("s/tree") }?.resolution == .merge)
        #expect(retry.nodes.first { $0.source == t.path("s/tree/b") }?.sourceMark == bMark && !retry.nodes.contains { $0.source == t.path("s/tree/a") })
        // The retry job creates the file exactly once; the first job offers no second retry.
        let id2 = try #require(await q.retry(id))
        await q.waitUntilIdle()
        #expect(await q.current().first { $0.id == id2 }?.state == .completed && t.read("dst/tree/b") == "B")
        #expect(await q.current().first { $0.id == id }?.failures.isEmpty == true)

        let t2 = try TempDir.make(["s/a": .file("1"), "dst/": .folder])
        let p2 = try planner.copy([t2.path("s/a")], into: t2.path("dst"), policy: .skip)
        try "x".write(to: t2.path("s/a"), atomically: true, encoding: .utf8)
        let id3 = await q.enqueue(.plan(p2, title: "u", trash: trash, journal: nil)); await q.waitUntilIdle()
        #expect(await q.current().first { $0.id == id3 }?.hasFailures == true)
        await q.dismiss(id3)
        #expect(await q.current().first { $0.id == id3 }?.hasFailures == false && !t2.exists("dst/a"))
    }

    @Test("V13-AC-10 rate = bytes / running time; paused time is excluded; nothing before the first byte")
    func rateAndEta() {
        let start = Date(timeIntervalSince1970: 1_000)
        var p = OperationProgress(totalItems: 4, totalBytes: 400, started: start)
        #expect(p.bytesPerSecond(now: start.addingTimeInterval(10)) == nil && p.eta(now: start.addingTimeInterval(10)) == nil)
        p.doneBytes = 100
        #expect(p.bytesPerSecond(now: start.addingTimeInterval(10)) == 10 && p.eta(now: start.addingTimeInterval(10)) == 30)
        p.paused = 6                                                     // 6 of the 10 s were a pause
        #expect(p.bytesPerSecond(now: start.addingTimeInterval(10)) == 25 && p.eta(now: start.addingTimeInterval(10)) == 12)
        #expect(p.paused == 6)
        let clock = SteppingClock(step: 5), gate = PauseGate(clock: clock)
        gate.pause(); gate.resume()
        #expect(gate.pausedTotal == 5)
    }

    @Test("V13-AC-11 finished jobs: newest first, capped at 200, clearFinished keeps active jobs")
    func finishedList() async throws {
        let q = JobQueue()
        for i in 0..<205 { await q.enqueue(okJob("job \(i)")) }
        await q.waitUntilIdle()
        let f = await q.finished
        #expect(f.count == 200 && f.first?.title == "job 204" && f.last?.title == "job 5")
        let hold = Latch(), started = Latch()
        let id = await q.enqueue(okJob("busy", hold: hold, started: started))
        await started.wait()
        await q.clearFinished()
        let now = await q.current(); let fin = await q.finished
        #expect(now.map(\.id) == [id] && fin.isEmpty)
        await hold.release(); await q.waitUntilIdle()
        let fin2 = await q.finished; #expect(fin2.count == 1)
    }

    @Test("V13-AC-12 a job of several plans journals them with one batchID; batch undo reverses all")
    func batchJob() async throws {
        let t = try TempDir.make(["a": .file("1"), "b": .file("2"), "d1/": .folder, "d2/": .folder])
        let p1 = try planner.copy([t.path("a")], into: t.path("d1"), policy: .skip)
        let p2 = try planner.copy([t.path("b")], into: t.path("d2"), policy: .skip)
        let journal = try Journal(directory: t.path("journal"))
        let q = JobQueue()
        let id = await q.enqueue(batch: [p1, p2], title: "sync", trash: FolderTrash(root: t.url), journal: journal)
        await q.waitUntilIdle()
        #expect(await q.current().first { $0.id == id }?.state == .completed)
        let recs = await journal.records()
        let batch = try #require(recs.first?.batchID)
        #expect(recs.count == 2 && recs.allSatisfy { $0.batchID == batch })
        let plans = try UndoPlanner().plan(undoBatch: batch, all: recs)
        #expect(plans.count == 2)
        for p in plans { _ = await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(p) }
        #expect(!t.exists("d1/a") && !t.exists("d2/b") && t.exists("a"))
    }
}

/// Blocks the copier thread at a chosen file until the test has issued its queue call (the copier is synchronous).
final class Rendezvous: @unchecked Sendable {   // lock-guarded flag + semaphore
    private let lock = NSLock(), sem = DispatchSemaphore(value: 0)
    private var reached = false
    var isReached: Bool { lock.withLock { reached } }
    func arriveAndWait() { lock.withLock { reached = true }; sem.wait() }
    func release() { sem.signal() }
}

/// Copies file 1 normally; in file 2 it writes some bytes, reports progress, gets cancelled, and reports progress again.
final class CancelMidFileCopier: FileCopier, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func copy(_ from: URL, to: URL, clone: Bool, progress: @Sendable (Int64) -> Bool) throws(CoreError) -> Bool {
        let i = lock.withLock { n += 1; return n }
        if i == 1 { try fs(to.path) { try FileManager().copyItem(at: from, to: to) }; _ = progress(4); return true }
        try fs(to.path) { try Data("half".utf8).write(to: to) }
        guard progress(1), progress(2) else { return false }
        withUnsafeCurrentTask { $0?.cancel() }                      // cancel arrives in the middle of the file
        guard progress(3) else { return false }                     // the copier must be told to stop
        try fs(to.path) { try FileManager().removeItem(at: to); try FileManager().copyItem(at: from, to: to) }
        return true
    }
}

@Suite struct QueueControlTests {
    let planner = Planner()
    func files(_ n: Int) throws -> (TempDir, [URL]) {
        var items: [String: Fixture] = ["dst/": .folder]
        for i in 0..<n { items["s/f\(i)"] = .file("data\(i)") }
        let t = try TempDir.make(items)
        return (t, (0..<n).map { t.path("s/f\($0)") })
    }

    @Test("V13-AC-04 JobQueue.pause holds a RUNNING job at its next checkpoint and shows it paused; JobQueue.resume lets it finish")
    func pauseRunningJob() async throws {
        let (t, srcs) = try files(6)
        let plan = try planner.copy(srcs, into: t.path("dst"), policy: .skip)
        let copier = FakeCopier(), rv = Rendezvous()
        copier.onDone = { if $0 == 2 { rv.arriveAndWait() } }
        let q = JobQueue()
        let id = await q.enqueue(.plan(plan, title: "t", trash: FolderTrash(root: t.url), journal: nil, copier: copier))
        while !rv.isReached { await Task.yield() }
        await q.pause(id); rv.release()
        let gate = try #require(await q.gate(of: id))
        while !gate.isWaiting, await q.current().first(where: { $0.id == id })?.state != .completed { await Task.yield() }
        #expect(await q.current().first { $0.id == id }?.state == .paused)
        #expect(copier.copied == 2 && t.names("dst").count == 2)
        await q.resume(id); await q.waitUntilIdle()
        #expect(await q.current().first { $0.id == id }?.state == .completed && t.names("dst").count == 6)
    }

    @Test("V13-AC-05 JobQueue.cancel on a RUNNING plan job: cancelled, journal start + 4 effects + end")
    func cancelRunningJob() async throws {
        let (t, srcs) = try files(10)
        let plan = try planner.copy(srcs, into: t.path("dst"), policy: .skip)
        let journal = try Journal(directory: t.path("journal"))
        let copier = FakeCopier(), rv = Rendezvous()
        copier.onDone = { if $0 == 4 { rv.arriveAndWait() } }
        let q = JobQueue()
        let id = await q.enqueue(.plan(plan, title: "t", trash: FolderTrash(root: t.url), journal: journal, copier: copier))
        while !rv.isReached { await Task.yield() }
        await q.cancel(id); rv.release(); await q.waitUntilIdle()
        let s = try #require(await q.current().first { $0.id == id })
        #expect(s.state == .cancelled && s.outcome?.status == .cancelled)
        let rec = try #require(await journal.record(id: plan.id))
        #expect(rec.status == .cancelled && rec.effects.count == 4 && t.names("dst") == ["f0", "f1", "f2", "f3"])
    }

    @Test("V13-AC-06 a cancel that arrives inside a file stops the copier through `progress`: half file to Trash, not journaled, listed as partial")
    func cancelInsideCopier() async throws {
        let (t, srcs) = try files(2)
        let plan = try planner.copy(srcs, into: t.path("dst"), policy: .skip)
        let journal = try Journal(directory: t.path("journal"))
        let task = Task { await Executor(trash: FolderTrash(root: t.url), journal: journal, copier: CancelMidFileCopier()).run(plan) { _ in } }
        let out = await task.value
        #expect(out.status == .cancelled && out.partial == [t.path("dst/f1")])
        #expect(!t.exists("dst/f1") && t.exists(".Trash/f1") && t.exists("dst/f0"))
        let rec = try #require(await journal.record(id: plan.id))
        #expect(!rec.effects.contains { if case .created(let u, _) = $0 { u.lastPathComponent == "f1" } else { false } })
    }
}

@Suite struct ProposalJobTests {
    @Test("V13 carry-over: an AI proposal is one queue job; it runs after a held copy job, never beside it")
    func proposalWaitsInQueue() async throws {
        let t = try TempDir.make(["root/a.txt": .file("A"), "root/b.txt": .file("B")])
        let root = t.path("root").resolvingSymlinksInPath()
        let src = root.appendingPathComponent("a.txt")
        let step = ProposalStep(id: 0, kind: .rename, ref: nil, source: src, sourceMark: try FileMark.of(src),
                                folder: nil, name: "a2.txt", plannedPath: nil)
        let log = Log(), hold = Latch(), started = Latch()
        let runner = BatchRunner(roots: [root], trash: FolderTrash(root: t.url), journal: nil)
        let q = JobQueue()
        await q.enqueue(okJob("copy", log: log, hold: hold, started: started))
        await started.wait()
        let id = await q.enqueue(.proposal([step], runner: runner, title: "ai") { _ in Task { await log.add("proposal report") } })
        #expect(t.exists("root/a.txt") && !t.exists("root/a2.txt"))   // still queued behind the copy
        #expect(await q.current().first { $0.id == id }?.state == .queued)
        await hold.release()
        await q.waitUntilIdle()
        #expect(t.exists("root/a2.txt") && !t.exists("root/a.txt"))
        #expect(await q.current().first { $0.id == id }?.state == .completed)
    }

    @Test("an AI proposal cancelled while queued still reports exactly once (the window's busy gate depends on it)")
    func cancelledWhileQueuedReports() async throws {
        let t = try TempDir.make(["root/a.txt": .file("A")])
        let root = t.path("root").resolvingSymlinksInPath()
        let src = root.appendingPathComponent("a.txt")
        let step = ProposalStep(id: 0, kind: .rename, ref: nil, source: src, sourceMark: try FileMark.of(src),
                                folder: nil, name: "a2.txt", plannedPath: nil)
        let log = Log(), hold = Latch(), started = Latch()
        let runner = BatchRunner(roots: [root], trash: FolderTrash(root: t.url), journal: nil)
        let q = JobQueue()
        await q.enqueue(okJob("copy", log: log, hold: hold, started: started))
        await started.wait()
        let id = await q.enqueue(.proposal([step], runner: runner, title: "ai") { r in Task { await log.add(r.steps.allSatisfy { $0.status == .cancelled } ? "report cancelled" : "report other") } })
        await q.cancel(id)
        await hold.release()
        await q.waitUntilIdle()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await log.lines.filter { $0.hasPrefix("report") } == ["report cancelled"])
        #expect(await q.current().first { $0.id == id }?.state == .cancelled)
        #expect(t.exists("root/a.txt") && !t.exists("root/a2.txt"))
    }

    @Test("a job cancelled while RUNNING never fires its skipped hook (a proposal reports exactly once, from its body)")
    func cancelledWhileRunningNotSkipped() async throws {
        let log = Log(), hold = Latch(), started = Latch()
        var job = okJob("run", log: log, hold: hold, started: started)
        job.skipped = { Task { await log.add("skipped") } }
        let q = JobQueue()
        let id = await q.enqueue(job)
        await started.wait()
        await q.cancel(id)
        await hold.release()
        await q.waitUntilIdle()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await log.lines.filter { $0 == "skipped" }.isEmpty)
        #expect(await log.lines.contains("end run"))
    }
}
