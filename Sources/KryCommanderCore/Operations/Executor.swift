import Foundation

public struct Executor: Sendable {
    let trash: any Trash
    let clock: any Clock
    let journal: (any JournalSink)?

    public init(trash: any Trash, clock: any Clock = SystemClock(), journal: (any JournalSink)? = nil) {
        self.trash = trash; self.clock = clock; self.journal = journal
    }

    public func run(_ plan: OperationPlan, progress: @escaping @Sendable (OperationProgress) -> Void) async -> Outcome {
        var r = Run(plan: plan, trash: trash, clock: clock, journal: journal, progress: progress)
        await journal?.begin(plan)
        let outcome = await r.execute()
        await journal?.end(outcome)
        return outcome
    }
}

/// Mutable state of one execution. Never shared: lives on the stack of `Executor.run`.
private struct Run {
    let plan: OperationPlan
    let trash: any Trash
    let journal: (any JournalSink)?
    let progress: @Sendable (OperationProgress) -> Void
    var prog: OperationProgress
    var created: [URL] = [], replaced: [URL] = [], merged: [URL] = [], skipped: [URL] = [],
        trashed: [URL] = [], kept: [URL] = [], partial: [URL] = []

    init(plan: OperationPlan, trash: any Trash, clock: any Clock, journal: (any JournalSink)?,
         progress: @escaping @Sendable (OperationProgress) -> Void) {
        self.plan = plan; self.trash = trash; self.journal = journal; self.progress = progress
        prog = OperationProgress(totalItems: plan.totals.items, totalBytes: plan.totals.bytes, started: clock.now())
    }

    func outcome(_ status: Outcome.Status, _ error: CoreError? = nil) -> Outcome {
        Outcome(planID: plan.id, status: status, created: created, replaced: replaced, merged: merged,
                skipped: skipped, trashed: trashed, kept: kept, partial: partial, error: error)
    }

    mutating func execute() async -> Outcome {
        progress(prog)
        do {
            switch plan.kind {
            case .newFolder: try await newFolder()
            case .rename: try await rename()
            case .trash: try await trashAll()
            case .copy, .clone, .move:
                for g in plan.topLevel.indices {
                    if Task.isCancelled { return outcome(.cancelled) }
                    if try await transfer(group: g) == false { return outcome(.cancelled) }
                }
            default: throw CoreError.unsupported(plan.kind.rawValue)
            }
        } catch is CancellationError {
            return outcome(.cancelled)
        } catch let e as CoreError {
            return outcome(.failed, e)
        } catch {
            return outcome(.failed, .io(path: "", message: error.localizedDescription))
        }
        prog.doneItems = plan.totals.items; prog.doneBytes = plan.totals.bytes; prog.current = nil
        progress(prog)
        return outcome(.completed)
    }

    // MARK: single-item operations

    mutating func newFolder() async throws {
        let n = plan.topLevel[0]
        try fs(n.destination.path) { try FileManager().createDirectory(at: n.destination, withIntermediateDirectories: false) }
        created.append(n.destination)
        await journal?.record(plan.id, .createdFolder(n.destination))
    }

    mutating func rename() async throws {
        let n = plan.topLevel[0]
        try recheck(n.source, n.sourceMark)
        let fm = FileManager()
        if FileInfo.fold(n.source.lastPathComponent) == FileInfo.fold(n.destination.lastPathComponent) {
            // Case-only rename: two steps through a temp name (case-insensitive volumes refuse a direct one).
            let tmp = n.source.deletingLastPathComponent().appendingPathComponent(".krycommander-\(UUID().uuidString)")
            try fs(n.source.path) { try fm.moveItem(at: n.source, to: tmp) }
            try fs(n.destination.path) { try fm.moveItem(at: tmp, to: n.destination) }
        } else {
            try fs(n.destination.path) { try fm.moveItem(at: n.source, to: n.destination) }
        }
        created.append(n.destination)
        await journal?.record(plan.id, .moved(from: n.source, to: n.destination, n.sourceMark))
    }

    mutating func trashAll() async throws {
        var firstError: CoreError?
        for n in plan.topLevel {
            if Task.isCancelled { throw CancellationError() }
            prog.current = n.source
            do {
                try recheck(n.source, n.sourceMark)
                let map = try await trash.trash([n.source])
                trashed.append(n.source)
                await journal?.record(plan.id, .trashed(original: n.source, trashed: map[n.source] ?? n.source))
            } catch {
                // Keep going: later items are still attempted; failures are reported in `kept`.
                kept.append(n.source)
                firstError = firstError ?? (error as? CoreError) ?? .io(path: n.source.path, message: error.localizedDescription)
                continue
            }
            prog.doneItems += n.items; prog.doneBytes += n.bytes
            progress(prog)
        }
        if let e = firstError { throw e }
    }

    // MARK: copy / move

    func recheck(_ url: URL, _ mark: FileMark) throws(CoreError) {
        guard let now = try? FileMark.of(url), now == mark else { throw .changedSinceReview(url.path) }
    }

    /// Returns false when cancelled before finishing the group.
    mutating func transfer(group g: Int) async throws -> Bool {
        let top = plan.topLevel[g]
        let nodes = plan.nodes.filter { $0.group == g }
        for n in nodes {
            try recheck(n.source, n.sourceMark)
            if case .replace(let m) = n.resolution { try recheck(n.destination, m) }
        }
        if top.resolution == .skip { skipped.append(top.destination); return true }
        let isMove = plan.kind == .move
        let sameVolume = plan.strategy == .rename
        let fm = FileManager()

        // Same-volume move of a whole new item: one rename keeps inode, tags and everything else.
        if isMove, sameVolume, top.resolution == .create || { if case .rename = top.resolution { return true }; return false }() {
            try fs(top.destination.path) { try fm.moveItem(at: top.source, to: top.destination) }
            created.append(top.destination)
            await journal?.record(plan.id, .moved(from: top.source, to: top.destination, top.sourceMark))
            prog.doneItems += top.items; prog.doneBytes += top.bytes; progress(prog)
            return true
        }

        var anySkipped = false
        var copiedSources: [URL] = []
        var dirs: [PlannedNode] = []
        for n in nodes {
            if n.resolution == .skip { anySkipped = true; skipped.append(n.destination); continue }
            if n.kind == .directory {
                if n.resolution == .merge { merged.append(n.destination) }
                else {
                    try fs(n.destination.path) { try fm.createDirectory(at: n.destination, withIntermediateDirectories: false) }
                    created.append(n.destination)
                    await journal?.record(plan.id, .createdFolder(n.destination))
                }
                dirs.append(n); continue
            }
            if Task.isCancelled { partial.append(top.destination); return false }
            prog.current = n.source; progress(prog)
            if case .replace = n.resolution {
                do {
                    let map = try await trash.trash([n.destination])
                    await journal?.record(plan.id, .replaced(original: n.destination, trashed: map[n.destination] ?? n.destination))
                } catch {
                    throw CoreError.io(path: n.destination.path, message: error.localizedDescription)
                }
            }
            do {
                if isMove, sameVolume {
                    try fs(n.destination.path) { try fm.moveItem(at: n.source, to: n.destination) }
                } else {
                    try copyNode(n)
                    copiedSources.append(n.source)
                }
            } catch {
                partial.append(n.destination)
                throw error
            }
            if case .replace = n.resolution { replaced.append(n.destination) } else { created.append(n.destination) }
            // Same-volume move renamed the file: undo moves it back instead of trashing it.
            if isMove, sameVolume { await journal?.record(plan.id, .moved(from: n.source, to: n.destination, n.sourceMark)) }
            else { await journal?.record(plan.id, .created(n.destination, (try? FileMark.of(n.destination)) ?? n.sourceMark)) }   // destination's own mark: undo compares against it
            prog.doneItems += n.items; prog.doneBytes += n.bytes; progress(prog)
        }
        // Directory mtimes last: creating children would have changed them.
        for d in dirs.reversed() where d.resolution != .merge {   // merged folders already existed: keep their mtime
            try? fm.setAttributes([.modificationDate: d.sourceMark.modified], ofItemAtPath: d.destination.path)
        }
        guard isMove else { return true }

        // Move leftovers: cross-volume sources were copied and verified, now Trash them (never delete).
        // Same volume: files were renamed; a merged source folder is left holding only empty dirs -> Trash it.
        let toTrash: [URL]
        if sameVolume { toTrash = top.kind == .directory && !anySkipped ? [top.source] : [] }
        else { toTrash = anySkipped ? copiedSources : [top.source] }
        if !toTrash.isEmpty {
            do {
                let map = try await trash.trash(toTrash)
                for u in toTrash {
                    trashed.append(u)
                    await journal?.record(plan.id, .trashed(original: u, trashed: map[u] ?? u))
                }
            } catch {
                kept.append(contentsOf: toTrash)
                throw CoreError.io(path: top.source.path, message: error.localizedDescription)
            }
        }
        return true
    }

    /// Copy one file or symlink; verify size and restore mtime.
    func copyNode(_ n: PlannedNode) throws(CoreError) {
        let fm = FileManager()
        if n.kind == .symlink {
            try fs(n.source.path) {
                try fm.createSymbolicLink(atPath: n.destination.path,
                                          withDestinationPath: fm.destinationOfSymbolicLink(atPath: n.source.path))
            }
            return
        }
        try fs(n.destination.path) { try fm.copyItem(at: n.source, to: n.destination) }
        let got = try FileInfo.read(n.destination).mark.size
        if got != n.sourceMark.size { throw .verifyFailed(n.destination.path) }
        try? fm.setAttributes([.modificationDate: n.sourceMark.modified], ofItemAtPath: n.destination.path)
    }
}
