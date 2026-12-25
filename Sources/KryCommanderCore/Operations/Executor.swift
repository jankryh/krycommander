import Foundation

public struct Executor: Sendable {
    let trash: any Trash
    let clock: any Clock
    let journal: (any JournalSink)?
    let copier: any FileCopier
    let gate: PauseGate?

    public init(trash: any Trash, clock: any Clock = SystemClock(), journal: (any JournalSink)? = nil,
                copier: any FileCopier = FoundationCopier(), gate: PauseGate? = nil) {
        self.trash = trash; self.clock = clock; self.journal = journal; self.copier = copier; self.gate = gate
    }

    public func run(_ plan: OperationPlan, progress: @escaping @Sendable (OperationProgress) -> Void) async -> Outcome {
        var r = Run(plan: plan, trash: trash, clock: clock, journal: journal, progress: progress, copier: copier, gate: gate)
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
    let copier: any FileCopier
    let gate: PauseGate?
    var prog: OperationProgress
    var created: [URL] = [], replaced: [URL] = [], merged: [URL] = [], skipped: [URL] = [],
        trashed: [URL] = [], kept: [URL] = [], partial: [URL] = []
    var failures: [ItemFailure] = []

    init(plan: OperationPlan, trash: any Trash, clock: any Clock, journal: (any JournalSink)?,
         progress: @escaping @Sendable (OperationProgress) -> Void, copier: any FileCopier, gate: PauseGate?) {
        self.plan = plan; self.trash = trash; self.journal = journal; self.progress = progress
        self.copier = copier; self.gate = gate
        prog = OperationProgress(totalItems: plan.totals.items, totalBytes: plan.totals.bytes, started: clock.now())
    }

    func outcome(_ status: Outcome.Status, _ error: CoreError? = nil) -> Outcome {
        Outcome(planID: plan.id, status: status, created: created, replaced: replaced, merged: merged,
                skipped: skipped, trashed: trashed, kept: kept, partial: partial, error: error, failures: failures)
    }

    /// Progress with the time the gate was paused (rate and ETA exclude it).
    func report() { var p = prog; p.paused = gate?.pausedTotal ?? 0; progress(p) }

    /// Pause point: blocks while paused; true when the job was cancelled.
    func checkpoint() -> Bool { gate?.waitIfPaused(); return Task.isCancelled }

    mutating func execute() async -> Outcome {
        report()
        do {
            switch plan.kind {
            case .newFolder: try await newFolder()
            case .rename: try await rename()
            case .batchRename: try await batchRename()
            case .trash: try await trashAll()
            case .copy, .clone, .move:
                for g in plan.topLevel.indices {
                    if checkpoint() { return outcome(.cancelled) }
                    do {
                        if try await transfer(group: g) == false { return outcome(.cancelled) }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // One item failing never stops the job (ADR 0007); it is listed for Retry / Skip.
                        failures.append(ItemFailure(node: plan.topLevel[g], error: (error as? CoreError) ?? .io(path: plan.topLevel[g].source.path, message: error.localizedDescription)))
                    }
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
        report()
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

    /// All renames of one folder together (swaps, cycles and case-only changes go through temporary names).
    /// Marks are re-checked first; a failure rolls the moved items back, and what stays moved is journaled.
    mutating func batchRename() async throws {
        for n in plan.topLevel { try recheck(n.source, n.sourceMark) }
        if checkpoint() { throw CancellationError() }
        let r = BatchMove.perform(plan.topLevel.map { ($0.source, $0.destination) })
        for p in r.done {
            guard let n = plan.topLevel.first(where: { $0.source == p.from }) else { continue }
            created.append(n.destination)
            await journal?.record(plan.id, .moved(from: n.source, to: n.destination, n.sourceMark))
            prog.doneItems += 1
        }
        if let e = r.error { throw e }
    }

    mutating func trashAll() async throws {
        for n in plan.topLevel {
            if checkpoint() { throw CancellationError() }
            prog.current = n.source
            do {
                try recheck(n.source, n.sourceMark)
                let map = try await trash.trash([n.source])
                trashed.append(n.source)
                await journal?.record(plan.id, .trashed(original: n.source, trashed: map[n.source] ?? n.source))
            } catch {
                // Keep going: later items are still attempted; failures are reported in `kept` and `failures`.
                kept.append(n.source)
                failures.append(ItemFailure(node: n, error: (error as? CoreError) ?? .io(path: n.source.path, message: error.localizedDescription)))
                continue
            }
            prog.doneItems += n.items; prog.doneBytes += n.bytes
            report()
        }
    }

    // MARK: copy / move

    func recheck(_ url: URL, _ mark: FileMark) throws(CoreError) {
        guard let now = try? FileMark.of(url), now == mark else { throw .changedSinceReview(url.path) }
    }

    /// Returns false when cancelled before finishing the group.
    mutating func transfer(group g: Int) async throws -> Bool {
        let top = plan.topLevel[g]
        let all = plan.nodes.filter { $0.group == g }
        // Branch view: target subfolders this item needs (no source of their own, `.none` mark) are created first.
        let prefix = all.filter { $0.kind == .directory && $0.sourceMark == .none }
        let nodes = all.filter { !($0.kind == .directory && $0.sourceMark == .none) }
        for n in nodes {
            try recheck(n.source, n.sourceMark)
            if case .replace(let m) = n.resolution { try recheck(n.destination, m) }
        }
        if top.resolution == .skip { skipped.append(top.destination); return true }
        for p in prefix where p.resolution != .merge && !FileManager().fileExists(atPath: p.destination.path) {
            try fs(p.destination.path) { try FileManager().createDirectory(at: p.destination, withIntermediateDirectories: false) }
            created.append(p.destination)
            await journal?.record(plan.id, .createdFolder(p.destination))
        }
        let isMove = plan.kind == .move
        let sameVolume = plan.strategy == .rename
        let fm = FileManager()

        // Same-volume move of a whole new item: one rename keeps inode, tags and everything else.
        if isMove, sameVolume, top.resolution == .create || { if case .rename = top.resolution { return true }; return false }() {
            try fs(top.destination.path) { try fm.moveItem(at: top.source, to: top.destination) }
            created.append(top.destination)
            await journal?.record(plan.id, .moved(from: top.source, to: top.destination, top.sourceMark))
            prog.doneItems += top.items; prog.doneBytes += top.bytes; report()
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
            if checkpoint() { partial.append(top.destination); return false }
            prog.current = n.source; report()
            do {
                if case .replace = n.resolution {
                    do {
                        let map = try await trash.trash([n.destination])
                        await journal?.record(plan.id, .replaced(original: n.destination, trashed: map[n.destination] ?? n.destination))
                    } catch {
                        throw CoreError.io(path: n.destination.path, message: error.localizedDescription)
                    }
                }
                if isMove, sameVolume {
                    try fs(n.destination.path) { try fm.moveItem(at: n.source, to: n.destination) }
                } else if try copyNode(n) {
                    copiedSources.append(n.source)
                } else {
                    // Stopped inside the file: the half-written copy was created by this job, so it goes to the Trash,
                    // is not journaled as created and a cross-volume move never trashes its source.
                    if fm.fileExists(atPath: n.destination.path) {
                        _ = try? await trash.trash([n.destination])
                        partial.append(n.destination)
                    }
                    return false
                }
            } catch {
                // This item failed; the rest of the group and the job go on (ADR 0007). Its source stays where it is.
                partial.append(n.destination)
                failures.append(ItemFailure(node: n, error: (error as? CoreError) ?? .io(path: n.source.path, message: error.localizedDescription)))
                anySkipped = true
                continue
            }
            if case .replace = n.resolution { replaced.append(n.destination) } else { created.append(n.destination) }
            // Same-volume move renamed the file: undo moves it back instead of trashing it.
            if isMove, sameVolume { await journal?.record(plan.id, .moved(from: n.source, to: n.destination, n.sourceMark)) }
            else { await journal?.record(plan.id, .created(n.destination, (try? FileMark.of(n.destination)) ?? n.sourceMark)) }   // destination's own mark: undo compares against it
            prog.doneItems += n.items; prog.doneBytes += n.bytes; report()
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
                // Only the Trash step failed: the copy is done and journaled, so a retry must trash again, not copy again.
                kept.append(contentsOf: toTrash)
                let left = toTrash.enumerated().compactMap { i, u -> PlannedNode? in
                    guard let info = try? FileInfo.read(u) else { return nil }
                    return PlannedNode(source: u, destination: u, kind: info.kind, sourceMark: info.mark, resolution: .create,
                                       bytes: 0, items: 1, group: i)
                }
                failures.append(ItemFailure(node: top, error: .io(path: top.source.path, message: error.localizedDescription),
                                            trashOnly: left.isEmpty ? nil : left))
            }
        }
        return true
    }

    /// Copy one file or symlink; verify size and restore mtime. False = stopped by cancel inside the file.
    func copyNode(_ n: PlannedNode) throws(CoreError) -> Bool {
        let fm = FileManager()
        if n.kind == .symlink {
            try fs(n.source.path) {
                try fm.createSymbolicLink(atPath: n.destination.path,
                                          withDestinationPath: fm.destinationOfSymbolicLink(atPath: n.source.path))
            }
            return true
        }
        let base = prog, gate = gate, progress = progress
        let finished = try copier.copy(n.source, to: n.destination, clone: plan.cloneCopy) { bytes in
            gate?.waitIfPaused()
            if Task.isCancelled { return false }
            var p = base; p.doneBytes += bytes; p.paused = gate?.pausedTotal ?? 0; progress(p)
            return true
        }
        if !finished { return false }
        let got = try FileInfo.read(n.destination).mark.size
        if got != n.sourceMark.size { throw .verifyFailed(n.destination.path) }
        try? fm.setAttributes([.modificationDate: n.sourceMark.modified], ofItemAtPath: n.destination.path)
        return true
    }
}
