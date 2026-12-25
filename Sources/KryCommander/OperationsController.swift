import AppKit
import KryCommanderCore

/// Thin adapter between the window and Core's `JobQueue` (ADR 0007). It enqueues reviewed plans and shows what the queue
/// reports; it decides nothing. The only place in the app that constructs Core executors.
@MainActor final class OperationsController {
    let queue = JobQueue()
    var onStatus: ((String) -> Void)?
    var onFinished: (() -> Void)?
    var onError: ((String) -> Void)?
    var onJobs: (([JobSnapshot]) -> Void)?
    var journal: Journal?
    private(set) var jobs: [JobSnapshot] = []
    private var lastUpdate = Date.distantPast
    private var active: Set<UUID> = []
    private var observer: Task<Void, Never>?

    var isRunning: Bool { jobs.contains { [.queued, .running, .paused].contains($0.state) } }

    init() {
        observer = Task { [weak self] in
            guard let q = self?.queue else { return }
            for await s in await q.snapshots { self?.apply(s) }
        }
    }

    // MARK: enqueue

    func run(_ plan: OperationPlan) {
        queue.enqueueLater(.plan(plan, title: title(plan), trash: WorkspaceTrash(), journal: journal, copier: CopyfileCopier()))
    }

    /// New folder and single rename stay immediate, outside the queue (one syscall, the name sheet is the approval).
    func runImmediate(_ plan: OperationPlan) {
        let exec = Executor(trash: WorkspaceTrash(), journal: journal)
        onStatus?(L("status.working"))
        Task { [weak self] in self?.report(await exec.run(plan) { _ in }, title: "") }
    }

    func run(proposal steps: [ProposalStep], runner: BatchRunner, report: @escaping @Sendable (BatchReport) -> Void) {
        queue.enqueueLater(.proposal(steps, runner: runner, title: L("job.proposal", steps.count), report: report))
    }

    func run(batch plans: [OperationPlan], title: String) {
        Task { [queue, journal] in await queue.enqueue(batch: plans, title: title, trash: WorkspaceTrash(), journal: journal, copier: CopyfileCopier()) }
    }

    func run(split plan: SplitPlan, title: String) {
        queue.enqueueLater(.split(plan, title: title, provider: CryptoKitDigestProvider(), trash: WorkspaceTrash(), journal: journal))
    }

    func run(join plan: JoinPlan, title: String, report: @escaping @Sendable (JoinVerdict?) -> Void) {
        queue.enqueueLater(.join(plan, title: title, provider: CryptoKitDigestProvider(), trash: WorkspaceTrash(), journal: journal, report: report))
    }

    func run(zip plan: ZipPlan) {
        queue.enqueueLater(.zip(plan, title: title(plan.operation), run: ArchiveTool.run, trash: WorkspaceTrash(), journal: journal))
    }

    /// A read-only job (checksums): the queue gives it progress, pause and cancel; no plan, no journal.
    func run(job: Job) { queue.enqueueLater(job) }

    /// A reviewed SFTP plan (download, upload, rename, New Folder, delete): the same queue, progress and Cancel as a local job.
    func run(remote plan: RemotePlan, title: String, transport: any RemoteTransport) {
        queue.enqueueLater(.remote(plan, title: title, transport: transport, trash: WorkspaceTrash(), journal: journal))
    }

    func run(undo plan: UndoPlan) { run(undoBatch: [plan]) }

    func run(undoBatch plans: [UndoPlan]) {
        queue.enqueueLater(.undo(plans, title: L("job.undo", plans.count), trash: WorkspaceTrash(), journal: journal))
    }

    // MARK: control

    func cancel() { Task { await queue.cancelAll() } }
    func pause(_ id: UUID) { Task { await queue.pause(id) } }
    func resume(_ id: UUID) { Task { await queue.resume(id) } }
    func cancel(_ id: UUID) { Task { await queue.cancel(id) } }
    func retry(_ id: UUID) { Task { await queue.retry(id) } }
    func skip(_ id: UUID) { Task { await queue.dismiss(id) } }
    func clearFinished() { Task { await queue.clearFinished() } }

    /// Quit: cancel everything and wait up to 5 s for the journal `end` lines (ADR 0007).
    func cancelAllAndWait() async {
        await queue.cancelAll()
        for _ in 0..<50 { if !(await queue.hasActiveJobs) { return }; try? await Task.sleep(for: .milliseconds(100)) }
    }

    // MARK: observing

    private func apply(_ s: [JobSnapshot]) {
        let now = Date()
        let activeNow = Set(s.filter { [.queued, .running, .paused].contains($0.state) }.map(\.id))
        let ended = active.subtracting(activeNow)
        jobs = s; active = activeNow
        for id in ended { if let j = s.first(where: { $0.id == id }), let o = j.outcome { report(o, title: j.title) } }
        if let r = s.first(where: { $0.state == .running }), let p = r.progress, now.timeIntervalSince(lastUpdate) > 0.1 {
            lastUpdate = now
            let eta = p.eta(now: now).map { Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow)) } ?? "…"
            onStatus?(L("status.progress", p.doneItems, p.totalItems, formatBytes(p.doneBytes), formatBytes(p.totalBytes), eta))
        }
        onJobs?(s)
    }

    private func report(_ outcome: Outcome, title: String) {
        switch outcome.status {
        case .completed:
            onStatus?(outcome.failures.isEmpty ? L("status.done") : L("status.doneFailures", outcome.failures.count))
        case .cancelled: onStatus?(L("status.cancelled"))
        case .failed: onStatus?(L("status.failed")); if let e = outcome.error { onError?(message(for: e)) }
        }
        onFinished?()
    }

    private func title(_ plan: OperationPlan) -> String {
        let first = plan.topLevel.first?.source.lastPathComponent ?? ""
        let n = plan.topLevel.count
        return n == 1 ? L("job.\(plan.kind.rawValue).one", first) : L("job.\(plan.kind.rawValue)", n)
    }
}

extension JobQueue {
    /// The queue is an actor; the adapter enqueues from the main actor without awaiting.
    nonisolated func enqueueLater(_ job: Job) { Task { await self.enqueue(job) } }
}

extension OperationsController {
    /// Temporary extraction for Return / drag-out: not a user operation, so no journal and no queue entry.
    /// Kept here so the adapter stays the only place that builds Core executors.
    nonisolated static func runTemp(_ plan: ZipPlan) async -> Outcome {
        await ZipExecutor(run: ArchiveTool.run, trash: WorkspaceTrash(), journal: nil).execute(plan)
    }
}
