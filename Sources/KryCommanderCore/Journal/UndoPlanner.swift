import Foundation

/// One step of an undo plan. Execution order is fixed by `UndoPlan.steps` (M2-AC-14).
public enum UndoStep: Sendable, Equatable {
    case recreateFolder(URL)
    case restore(trashed: URL, to: URL)
    case moveBack(from: URL, to: URL, expected: FileMark)
    case trash(URL, expected: FileMark)          // created file: must still carry the recorded mark
    case trashEmptyFolder(URL)                   // created folder: only when empty by then
}

public struct UndoPlan: Sendable {
    public let id = UUID()
    public let undoOf: UUID
    public let steps: [UndoStep]
}

public struct UndoPlanner: Sendable {
    public init() {}

    /// Newest operation that can still be undone (not an undo itself, not already undone, has effects).
    public func latestUndoable(in all: [OperationRecord]) -> OperationRecord? { all.last { canUndo($0, in: all) } }

    public func canUndo(_ r: OperationRecord, in all: [OperationRecord]) -> Bool {
        r.kind != .undo && !r.effects.isEmpty && !r.effects.contains(where: { if case .remote = $0 { true } else { false } }) && !all.contains { $0.undoOf == r.id }
    }

    /// Builds the inverse plan from the *recorded* effects. Refuses instead of guessing.
    public func plan(undo r: OperationRecord, all: [OperationRecord]) throws(CoreError) -> UndoPlan {
        if r.kind == .undo { throw .notUndoable(r.items.first ?? "") }
        if all.contains(where: { $0.undoOf == r.id }) { throw .alreadyUndone(r.items.first ?? "") }
        if r.effects.isEmpty { throw .notUndoable(r.items.first ?? "") }
        if r.effects.contains(where: { if case .remote = $0 { true } else { false } }) { throw .notUndoable(r.items.first ?? "") }   // a server has no Trash (ADR 0009)
        let fm = FileManager()
        var recreate: [UndoStep] = [], restore: [UndoStep] = [], back: [UndoStep] = []
        var trashFiles: [UndoStep] = [], trashFolders: [UndoStep] = [], restoreReplaced: [UndoStep] = []
        var freed = Set<String>()                    // paths that will be vacated before the step that needs them

        // Pass 1: what leaves its place (created items are trashed, moved items go back).
        for e in r.effects {
            switch e {
            case .created(let u, let mark):
                guard let now = try? FileMark.of(u) else { throw .changedSince(u.path) }
                guard now == mark else { throw .changedSince(u.path) }
                trashFiles.append(.trash(u, expected: mark)); freed.insert(u.path)
            case .moved(let from, let to, let mark):
                guard let now = try? FileMark.of(to), now == mark else { throw .changedSince(to.path) }
                back.append(.moveBack(from: to, to: from, expected: mark)); freed.insert(to.path)
            case .createdFolder(let u):
                guard (try? FileInfo.read(u))?.kind == .directory else { throw .changedSince(u.path) }
                trashFolders.append(.trashEmptyFolder(u)); freed.insert(u.path)
            default: break
            }
        }
        // Pass 2: what comes back must find a free place and an existing source.
        func occupied(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) || (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil }
        for e in r.effects {
            switch e {
            case .trashed(let original, let trashed):
                guard fm.fileExists(atPath: trashed.path) else { throw .missingInTrash(trashed.path) }
                if occupied(original) && !freed.contains(original.path) { throw .originalOccupied(original.path) }
                restore.append(.restore(trashed: trashed, to: original))
            case .replaced(let original, let trashed):
                guard fm.fileExists(atPath: trashed.path) else { throw .missingInTrash(trashed.path) }
                if occupied(original) && !freed.contains(original.path) { throw .originalOccupied(original.path) }
                restoreReplaced.append(.restore(trashed: trashed, to: original))
            case .removedEmptyFolder(let u):
                if occupied(u) { throw .originalOccupied(u.path) }
                recreate.append(.recreateFolder(u))
            default: break
            }
        }
        // Move-backs to an occupied origin are refused (never replace). Case-folded: on APFS `A.TXT` and `a.txt` are one name.
        let freedFolded = Set(freed.map { FileInfo.fold($0) })
        for case .moveBack(_, let to, _) in back where occupied(to) && !freedFolded.contains(FileInfo.fold(to.path)) { throw .originalOccupied(to.path) }
        // A name that another move-back vacates (swap, cycle, case-only rename) is reached through a temporary name.
        let vacating = Set(back.compactMap { s -> String? in if case .moveBack(let from, _, _) = s { FileInfo.fold(from.path) } else { nil } })
        var direct: [UndoStep] = [], tempOut: [UndoStep] = [], tempIn: [UndoStep] = []
        let tag = UUID().uuidString
        for (i, s) in back.reversed().enumerated() {
            guard case .moveBack(let from, let to, let mark) = s else { continue }
            if vacating.contains(FileInfo.fold(to.path)) {
                let tmp = from.deletingLastPathComponent().appendingPathComponent(".krycommander-undo-\(tag)-\(i)")
                tempOut.append(.moveBack(from: from, to: tmp, expected: mark))
                tempIn.append(.moveBack(from: tmp, to: to, expected: mark))
            } else { direct.append(s) }
        }
        // Deeper paths first so children go before their folder; restores parent-first.
        let deepFirst: (UndoStep, UndoStep) -> Bool = { $0.depth > $1.depth }
        let steps = recreate + restore + direct + tempOut + tempIn + trashFiles.sorted(by: deepFirst)
            + trashFolders.sorted(by: deepFirst) + restoreReplaced
        return UndoPlan(undoOf: r.id, steps: steps)
    }

    /// Batch undo (M4-AC-08): one plan per still-undoable step of the batch, newest step first.
    public func plan(undoBatch batch: UUID, all: [OperationRecord]) throws(CoreError) -> [UndoPlan] {
        let members = all.filter { $0.batchID == batch }
        if members.isEmpty { throw .notUndoable(batch.uuidString) }
        let todo = members.filter { canUndo($0, in: all) }.reversed()
        if todo.isEmpty { throw .alreadyUndone(batch.uuidString) }
        var plans: [UndoPlan] = []
        for r in todo { plans.append(try plan(undo: r, all: all)) }
        return plans
    }
}

extension UndoStep {
    var path: String {
        switch self {
        case .recreateFolder(let u), .trash(let u, _), .trashEmptyFolder(let u): u.path
        case .restore(_, let to): to.path
        case .moveBack(let from, _, _): from.path
        }
    }
    var depth: Int { path.split(separator: "/").count }
}

public struct UndoReport: Sendable {
    public let done: [UndoStep], notDone: [UndoStep]
    public let error: CoreError?
    public var completed: Bool { error == nil && notDone.isEmpty }
}

public struct UndoExecutor: Sendable {
    let trash: any Trash
    let journal: Journal?
    public init(trash: any Trash, journal: Journal? = nil) { self.trash = trash; self.journal = journal }

    /// Runs the plans of a batch undo in order; stops after the first one that did not complete.
    public func run(batch plans: [UndoPlan]) async -> [UndoReport] {
        var reports: [UndoReport] = []
        for p in plans {
            let r = await run(p); reports.append(r)
            if !r.completed { break }
        }
        return reports
    }

    /// Re-checks each step right before it runs and stops at the first failure.
    public func run(_ plan: UndoPlan) async -> UndoReport {
        let fm = FileManager()
        await journal?.beginUndo(id: plan.id, of: plan.undoOf, items: plan.steps.map(\.path))
        var done: [UndoStep] = []
        var failure: CoreError?
        for step in plan.steps {
            if Task.isCancelled { failure = .noOp; break }
            do {
                switch step {
                case .recreateFolder(let u):
                    try fs(u.path) { try fm.createDirectory(at: u, withIntermediateDirectories: false) }
                case .restore(let trashed, let to):
                    guard fm.fileExists(atPath: trashed.path) else { throw CoreError.missingInTrash(trashed.path) }
                    guard !fm.fileExists(atPath: to.path) else { throw CoreError.originalOccupied(to.path) }
                    try fs(to.path) { try fm.moveItem(at: trashed, to: to) }
                    await journal?.record(plan.id, .moved(from: trashed, to: to, try FileMark.of(to)))
                case .moveBack(let from, let to, let expected):
                    guard (try? FileMark.of(from)) == expected else { throw CoreError.changedSince(from.path) }
                    guard !fm.fileExists(atPath: to.path) else { throw CoreError.originalOccupied(to.path) }
                    try fs(to.path) { try fm.moveItem(at: from, to: to) }
                    await journal?.record(plan.id, .moved(from: from, to: to, expected))
                case .trash(let u, let expected):
                    guard (try? FileMark.of(u)) == expected else { throw CoreError.changedSince(u.path) }
                    let map = try await trash.trash([u])
                    await journal?.record(plan.id, .trashed(original: u, trashed: map[u] ?? u))
                case .trashEmptyFolder(let u):
                    let left = (try? fm.contentsOfDirectory(atPath: u.path)) ?? []
                    guard left.isEmpty else { throw CoreError.changedSince(u.path) }
                    let map = try await trash.trash([u])
                    await journal?.record(plan.id, .trashed(original: u, trashed: map[u] ?? u))
                }
                done.append(step)
            } catch {
                failure = (error as? CoreError) ?? .io(path: step.path, message: error.localizedDescription)
                break
            }
        }
        let notDone = Array(plan.steps.dropFirst(done.count))
        await journal?.finish(plan.id, failure == nil ? .completed : .failed)
        return UndoReport(done: done, notDone: notDone, error: failure)
    }
}
