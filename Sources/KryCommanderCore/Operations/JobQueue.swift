import Foundation

public enum JobState: String, Sendable, Codable { case queued, running, paused, completed, cancelled, failed }

/// Work the queue runs: gets the job's pause gate and a progress sink, returns the outcome (ADR 0007).
public struct Job: Sendable {
    public typealias Body = @Sendable (PauseGate, @escaping @Sendable (OperationProgress) -> Void) async -> Outcome
    public let title: String
    let body: Body
    /// Builds the follow-up job that retries `failures` (nil for jobs that cannot be retried).
    let retry: (@Sendable ([ItemFailure]) -> Job)?
    /// Called when the job ends cancelled without its body ever running (cancelled while queued or paused).
    var skipped: (@Sendable () -> Void)?

    public init(title: String, retry: (@Sendable ([ItemFailure]) -> Job)? = nil, body: @escaping Body) {
        self.title = title; self.body = body; self.retry = retry
    }

    /// One reviewed plan through the `Executor`.
    public static func plan(_ plan: OperationPlan, title: String, trash: any Trash, journal: (any JournalSink)?,
                            copier: any FileCopier = FoundationCopier(), clock: any Clock = SystemClock()) -> Job {
        Job(title: title, retry: { failures in
            // A move whose copy is done and only whose source Trash failed retries just the Trash (never the copy again).
            let trashOnly = failures.compactMap(\.trashOnly).flatMap { $0 }
            let rest = failures.filter { $0.trashOnly == nil }
            let trashPlan = OperationPlan(kind: .trash, policy: .stopOnConflict, destinationFolder: nil, topLevel: trashOnly,
                                          nodes: trashOnly, strategy: nil)
            if rest.isEmpty { return Job.plan(trashPlan, title: title, trash: trash, journal: journal, copier: copier, clock: clock) }
            let copyRetry = plan.retrying(rest)
            if trashOnly.isEmpty { return Job.plan(copyRetry, title: title, trash: trash, journal: journal, copier: copier, clock: clock) }
            return Job(title: title) { gate, progress in
                let exec = Executor(trash: trash, clock: clock, journal: journal, copier: copier, gate: gate)
                let a = await exec.run(copyRetry, progress: progress)
                let b = await exec.run(trashPlan, progress: progress)
                return Outcome(planID: a.planID, status: a.status == .completed ? b.status : a.status, error: a.error ?? b.error,
                               failures: a.failures + b.failures)
            }
        }) { gate, progress in
            await Executor(trash: trash, clock: clock, journal: journal, copier: copier, gate: gate).run(plan, progress: progress)
        }
    }

    /// Several plans journaled under one `batchID`; stops after the first plan that did not complete.
    public static func batch(_ plans: [OperationPlan], title: String, trash: any Trash, journal: Journal?,
                             copier: any FileCopier = FoundationCopier(), clock: any Clock = SystemClock()) -> Job {
        Job(title: title) { gate, progress in
            let sink: (any JournalSink)? = journal.map { BatchSink(journal: $0, batch: UUID()) }
            let exec = Executor(trash: trash, clock: clock, journal: sink, copier: copier, gate: gate)
            var last = Outcome(planID: plans.first?.id ?? UUID(), status: .completed)
            var all: [Outcome] = [], prior = Totals()
            for p in plans {
                let base = prior
                last = await exec.run(p) { var q = $0; q.doneItems += base.items; q.doneBytes += base.bytes
                    q.totalItems += base.items; q.totalBytes += base.bytes; progress(q) }
                all.append(last)
                prior.items += p.totals.items; prior.bytes += p.totals.bytes
                if last.status != .completed { break }
            }
            func cat(_ k: KeyPath<Outcome, [URL]>) -> [URL] { all.flatMap { $0[keyPath: k] } }
            return Outcome(planID: plans.first?.id ?? last.planID, status: last.status, created: cat(\.created),
                           replaced: cat(\.replaced), merged: cat(\.merged), skipped: cat(\.skipped), trashed: cat(\.trashed),
                           kept: cat(\.kept), partial: cat(\.partial), error: last.error, failures: all.flatMap(\.failures))
        }
    }
}

public struct JobSnapshot: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let state: JobState
    public let progress: OperationProgress?
    public let outcome: Outcome?
    public let failures: [ItemFailure]
    public var hasFailures: Bool { !failures.isEmpty }
    public static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.state == b.state && a.progress == b.progress && a.failures == b.failures
            && a.outcome?.planID == b.outcome?.planID
    }
}

/// One global, sequential queue of jobs for the session (ADR 0007). Not persisted; the journal is the durable record.
public actor JobQueue {
    public static let maxFinished = 200

    private struct Entry {
        let id: UUID
        let job: Job
        let gate: PauseGate
        var state: JobState = .queued
        var held = false                       // paused while still queued
        var progress: OperationProgress?
        var outcome: Outcome?
        var failures: [ItemFailure] = []
        var task: Task<Void, Never>?
        var snapshot: JobSnapshot { JobSnapshot(id: id, title: job.title, state: state, progress: progress, outcome: outcome, failures: failures) }
    }

    private var live: [Entry] = []              // queued + running, FIFO
    private var done: [Entry] = []              // newest first
    private var continuations: [UUID: AsyncStream<[JobSnapshot]>.Continuation] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private let clock: any Clock

    public init(clock: any Clock = SystemClock()) { self.clock = clock }

    // MARK: observing

    /// Active jobs first (queue order), then finished jobs newest first. The current list is yielded immediately.
    public var snapshots: AsyncStream<[JobSnapshot]> {
        let key = UUID()
        let (stream, cont) = AsyncStream<[JobSnapshot]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuations[key] = cont
        cont.onTermination = { [weak self] _ in Task { await self?.drop(key) } }
        cont.yield(current())
        return stream
    }
    private func drop(_ key: UUID) { continuations[key] = nil }

    public func current() -> [JobSnapshot] { (live + done).map(\.snapshot) }
    public var finished: [JobSnapshot] { done.map(\.snapshot) }
    public var hasActiveJobs: Bool { !live.isEmpty }

    /// Returns when nothing is queued or running (tests and the quit prompt).
    public func waitUntilIdle() async {
        if live.isEmpty { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    func gate(of id: UUID) -> PauseGate? { live.first { $0.id == id }?.gate }

    private func publish() {
        let s = current()
        for c in continuations.values { c.yield(s) }
        if live.isEmpty { let w = idleWaiters; idleWaiters = []; w.forEach { $0.resume() } }
    }

    // MARK: control

    @discardableResult
    public func enqueue(_ job: Job) -> UUID {
        let e = Entry(id: UUID(), job: job, gate: PauseGate(clock: clock))
        live.append(e)
        startNext(); publish()
        return e.id
    }

    @discardableResult
    public func enqueue(batch plans: [OperationPlan], title: String, trash: any Trash, journal: Journal?,
                        copier: any FileCopier = FoundationCopier()) -> UUID {
        enqueue(.batch(plans, title: title, trash: trash, journal: journal, copier: copier, clock: clock))
    }

    public func pause(_ id: UUID) {
        guard let i = live.firstIndex(where: { $0.id == id }) else { return }
        switch live[i].state {
        case .queued: live[i].held = true; live[i].state = .paused
        case .running: live[i].gate.pause(); live[i].state = .paused
        default: return
        }
        publish()
    }

    public func resume(_ id: UUID) {
        guard let i = live.firstIndex(where: { $0.id == id }), live[i].state == .paused else { return }
        if live[i].task == nil { live[i].held = false; live[i].state = .queued }
        else { live[i].state = .running; live[i].gate.resume() }
        startNext(); publish()
    }

    /// A queued job ends as cancelled without running (no journal entry); a running one stops at its next checkpoint.
    public func cancel(_ id: UUID) {
        guard let i = live.firstIndex(where: { $0.id == id }) else { return }
        if let t = live[i].task { t.cancel(); live[i].gate.resume(); return }     // finishes through `finish`
        var e = live.remove(at: i)
        e.state = .cancelled; e.outcome = Outcome(planID: e.id, status: .cancelled)
        e.job.skipped?()
        archive(e); startNext(); publish()
    }

    public func cancelAll() { for id in live.map(\.id) { cancel(id) } }

    /// Skip: forget the failures of a finished job without touching files.
    public func dismiss(_ id: UUID) {
        guard let i = done.firstIndex(where: { $0.id == id }) else { return }
        done[i].failures = []; publish()
    }

    /// Retry: enqueue a new job for the failed items (no second review; marks are re-checked when it runs).
    @discardableResult
    public func retry(_ id: UUID) -> UUID? {
        guard let i = done.firstIndex(where: { $0.id == id }), !done[i].failures.isEmpty, let make = done[i].job.retry else { return nil }
        let failures = done[i].failures
        done[i].failures = []
        return enqueue(make(failures))
    }

    public func clearFinished() { done = []; publish() }

    // MARK: running

    private func startNext() {
        guard !live.contains(where: { $0.task != nil }),
              let i = live.firstIndex(where: { !$0.held && $0.state == .queued }) else { return }
        let id = live[i].id, job = live[i].job, gate = live[i].gate
        live[i].state = .running
        live[i].task = Task { [weak self] in
            let outcome = await job.body(gate) { [weak self] p in Task { await self?.update(id, p) } }
            await self?.finish(id, outcome)
        }
    }

    private func update(_ id: UUID, _ p: OperationProgress) {
        guard let i = live.firstIndex(where: { $0.id == id }), live[i].task != nil else { return }
        live[i].progress = p; publish()
    }

    private func finish(_ id: UUID, _ outcome: Outcome) {
        guard let i = live.firstIndex(where: { $0.id == id }) else { return }
        var e = live.remove(at: i)
        e.task = nil; e.outcome = outcome; e.failures = outcome.failures
        e.state = switch outcome.status { case .completed: .completed; case .cancelled: .cancelled; case .failed: .failed }
        archive(e); startNext(); publish()
    }

    private func archive(_ e: Entry) {
        done.insert(e, at: 0)
        if done.count > Self.maxFinished { done.removeLast(done.count - Self.maxFinished) }
    }
}
