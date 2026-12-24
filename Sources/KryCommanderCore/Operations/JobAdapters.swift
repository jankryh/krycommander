import Foundation

/// Jobs for the other executors, so every file operation goes through the one queue (ADR 0007).
extension Job {
    /// Reviewed undo steps (one plan, or the plans of a batch undo); stops after the first plan that did not complete.
    public static func undo(_ plans: [UndoPlan], title: String, trash: any Trash, journal: Journal?) -> Job {
        Job(title: title) { gate, progress in
            let exec = UndoExecutor(trash: trash, journal: journal)
            let total = plans.reduce(0) { $0 + $1.steps.count }
            var doneSteps = 0, error: CoreError?
            for p in plans {
                if Task.isCancelled { return Outcome(planID: p.id, status: .cancelled) }
                gate.waitIfPaused()
                let r = await exec.run(p)
                doneSteps += r.done.count
                progress(OperationProgress(doneItems: doneSteps, totalItems: total, totalBytes: 0, started: Date()))
                if !r.completed { error = r.error ?? .noOp; break }
            }
            let id = plans.first?.id ?? UUID()
            guard let e = error else { return Outcome(planID: id, status: .completed) }
            return Outcome(planID: id, status: e == .noOp ? .cancelled : .failed, error: e == .noOp ? nil : e)
        }
    }

    /// An approved AI proposal: its steps run one after another inside one queue job, so they never overlap a user's copy (ADR 0007).
    /// `report` receives the step-by-step result for the window.
    public static func proposal(_ steps: [ProposalStep], runner: BatchRunner, title: String,
                                report: @escaping @Sendable (BatchReport) -> Void) -> Job {
        var job = Job(title: title) { gate, progress in
            gate.waitIfPaused()
            progress(OperationProgress(totalItems: steps.count, totalBytes: 0, started: Date()))
            let r = await runner.run(steps)
            report(r)
            // The window shows the per-step report itself, so the outcome carries no error (no second alert).
            let failed = r.precheck != nil || r.steps.contains { if case .failed = $0.status { return true }; return false }
            return Outcome(planID: r.batchID, status: failed ? .failed : r.completed ? .completed : .cancelled)
        }
        // Cancelled before it started: the body never runs, so report here (the window's busy gate is released by the report).
        job.skipped = { report(BatchReport(batchID: UUID(), steps: steps.map { ($0.id, .cancelled) }, precheck: nil)) }
        return job
    }

    /// ZIP / archive plan through `ZipExecutor`.
    public static func zip(_ plan: ZipPlan, title: String, run: @escaping ZipRunner, trash: any Trash, journal: Journal?) -> Job {
        Job(title: title) { gate, progress in
            gate.waitIfPaused()
            progress(OperationProgress(totalItems: plan.operation.totals.items, totalBytes: plan.operation.totals.bytes, started: Date()))
            return await ZipExecutor(run: run, trash: trash, journal: journal).execute(plan)
        }
    }
}
