import Foundation

/// Tags every operation of one proposal with the shared batch id in the journal.
struct BatchSink: JournalSink {
    let journal: Journal, batch: UUID
    func begin(_ plan: OperationPlan) async { await journal.begin(plan, batch: batch) }
    func record(_ planID: UUID, _ effect: Effect) async { await journal.record(planID, effect) }
    func end(_ outcome: Outcome) async { await journal.end(outcome) }
}

public enum StepStatus: Sendable, Equatable { case done, failed(CoreError), cancelled, notRun }

public struct BatchReport: Sendable, Equatable {
    public let batchID: UUID
    public let steps: [(id: Int, status: StepStatus)]
    /// Set when the pre-check refused the whole batch (then every step is `.notRun` and nothing was touched).
    public let precheck: CoreError?
    public var completed: Bool { precheck == nil && steps.allSatisfy { $0.status == .done } }
    public static func == (a: Self, b: Self) -> Bool {
        a.batchID == b.batchID && a.precheck == b.precheck && a.steps.count == b.steps.count
            && zip(a.steps, b.steps).allSatisfy { $0.id == $1.id && $0.status == $1.status }
    }
}

/// M4-AC-08. Pre-checks every selected step without touching the disk, then runs each one through the normal
/// `Planner` (`.stopOnConflict`) and `Executor`, journaled under one batch id. Stops at the first failure.
public struct BatchRunner: Sendable {
    let planner: Planner, trash: any Trash, journal: Journal?, roots: ApprovedRoots

    public init(roots: [URL], trash: any Trash, journal: Journal?, planner: Planner = Planner()) {
        self.roots = ApprovedRoots(roots); self.trash = trash; self.journal = journal; self.planner = planner
    }

    /// No effects: marks, parents, names and approved roots for the steps as selected.
    public func precheck(_ steps: [ProposalStep]) -> CoreError? {
        let fm = FileManager()
        var created = Set<String>(), taken: [String: Set<String>] = [:]
        func names(_ dir: URL) -> Set<String> {
            if taken[dir.path] == nil { taken[dir.path] = Set(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).map(FileInfo.fold)) }
            return taken[dir.path]!
        }
        func claim(_ n: String, in dir: URL) -> CoreError? {
            let f = FileInfo.fold(n)
            if names(dir).contains(f) { return .alreadyExists(dir.appendingPathComponent(n).path) }
            taken[dir.path]!.insert(f); return nil
        }
        func folder(_ t: ProposalStep.Target?) -> URL? { if case .existing(let u)? = t { return u }; return nil }
        for s in steps {
            if let src = s.source {
                guard roots.contains(src.resolvingSymlinksInPath()) else { return .permissionDenied(src.path) }
                guard let m = try? FileMark.of(src) else { return .notFound(src.path) }
                if m != s.sourceMark { return .changedSinceReview(src.path) }
            }
            switch s.kind {
            case .newFolder, .move:
                guard let dir = folder(s.folder) else { return .notFound(s.name ?? "") }
                guard roots.contains(dir) else { return .permissionDenied(dir.path) }
                if !created.contains(dir.path), (try? FileInfo.read(dir))?.kind != .directory { return .notFound(dir.path) }
                let n = s.kind == .newFolder ? s.name! : s.source!.lastPathComponent
                if let e = claim(n, in: dir) { return e }
                if s.kind == .newFolder { created.insert(dir.appendingPathComponent(n).path) }
            case .rename:
                let dir = s.source!.deletingLastPathComponent()
                var t = names(dir); t.remove(FileInfo.fold(s.source!.lastPathComponent)); taken[dir.path] = t
                if let e = claim(s.name!, in: dir) { return e }
            case .trash: break
            }
        }
        return nil
    }

    private func plan(_ s: ProposalStep) throws(CoreError) -> OperationPlan {
        switch s.kind {
        case .newFolder:
            guard case .existing(let dir)? = s.folder else { throw .notFound(s.name ?? "") }
            return try planner.newFolder(in: dir, name: s.name!)
        case .move:
            guard case .existing(let dir)? = s.folder else { throw .notFound(s.source!.path) }
            return try planner.move([s.source!], into: dir, policy: .stopOnConflict)
        case .rename: return try planner.rename(s.source!, to: s.name!)
        case .trash: return try planner.trash([s.source!])
        }
    }

    public func run(_ steps: [ProposalStep]) async -> BatchReport {
        let batch = UUID()
        if let e = precheck(steps) { return BatchReport(batchID: batch, steps: steps.map { ($0.id, .notRun) }, precheck: e) }
        let sink: (any JournalSink)? = journal.map { BatchSink(journal: $0, batch: batch) }
        let exec = Executor(trash: trash, journal: sink)
        var report: [(id: Int, status: StepStatus)] = [], stop = false
        for s in steps {
            if stop { report.append((s.id, .notRun)); continue }
            if Task.isCancelled { report.append((s.id, .cancelled)); stop = true; continue }
            do {
                let outcome = await exec.run(try plan(s)) { _ in }
                switch outcome.status {
                case .completed:
                    // Items that failed do not fail the job (ADR 0007), but a proposal step must not count as done.
                    if let f = outcome.failures.first { report.append((s.id, .failed(f.error))); stop = true }
                    else { report.append((s.id, .done)) }
                case .cancelled: report.append((s.id, .cancelled)); stop = true
                case .failed: report.append((s.id, .failed(outcome.error ?? .io(path: "", message: "")))); stop = true
                }
            } catch { report.append((s.id, .failed(error))); stop = true }
        }
        return BatchReport(batchID: batch, steps: report, precheck: nil)
    }
}

/// Refuses a second AI batch while one is queued or running (a double click on "Run" must not enqueue it twice).
public struct ProposalGate: Sendable, Equatable {
    public private(set) var pending = false
    public init() {}
    /// True when the caller may enqueue; the gate stays closed until `finish()`.
    public mutating func begin() -> Bool { if pending { return false }; pending = true; return true }
    public mutating func finish() { pending = false }
}
