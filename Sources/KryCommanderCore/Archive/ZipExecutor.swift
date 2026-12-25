import Foundation

/// Runs a plan's ZIP command (the app implements it with `Process`; tests inject a fake). No shell string.
public typealias ZipRunner = @Sendable (ZipCommand) async throws -> Void

/// Executes ZIP plans through a staging folder so nothing half-written ever lands next to user files.
public struct ZipExecutor: Sendable {
    let run: ZipRunner
    let trash: any Trash
    let journal: Journal?
    public init(run: @escaping ZipRunner, trash: any Trash, journal: Journal? = nil) {
        self.run = run; self.trash = trash; self.journal = journal
    }

    public func execute(_ plan: ZipPlan) async -> Outcome {
        let op = plan.operation
        await journal?.begin(op)
        var out = Outcome(planID: op.id, status: .completed)
        do {
            switch plan.kind {
            case .create: out = try await create(plan)
            case .extract: out = try await extract(plan)
            case .insert: out = try await insert(plan)
            }
        } catch is CancellationError {
            out = Outcome(planID: op.id, status: .cancelled)
        } catch {
            out = Outcome(planID: op.id, status: .failed, error: (error as? CoreError) ?? .io(path: plan.archive.path, message: error.localizedDescription))
        }
        await journal?.end(out)
        return out
    }

    private func create(_ p: ZipPlan) async throws -> Outcome {
        let fm = FileManager()
        for n in p.operation.topLevel { guard (try? FileMark.of(n.source)) == n.sourceMark else { throw CoreError.changedSinceReview(n.source.path) } }
        let staging = fm.temporaryDirectory.appendingPathComponent("krycommander-\(UUID().uuidString).\(p.format.fileExtension)")   // shortcut: staging lives in the OS temp folder (Core never deletes, M1-AC-19); the OS prunes leftovers
        if p.format == .zip { try await run(.create(sources: p.operation.topLevel.map(\.source), archive: staging)) }
        else {
            let parent = p.operation.topLevel[0].source.deletingLastPathComponent()
            try await run(ArchiveCommand.create(format: p.format, parent: parent, names: p.operation.topLevel.map { $0.source.lastPathComponent }, archive: staging))
        }
        guard fm.fileExists(atPath: staging.path) else { throw CoreError.verifyFailed(staging.path) }
        try fs(p.archive.path) { try fm.moveItem(at: staging, to: p.archive) }      // fails if the name appeared meanwhile: no overwrite
        await journal?.record(p.operation.id, .created(p.archive, try FileMark.of(p.archive)))
        return Outcome(planID: p.operation.id, status: .completed, created: [p.archive])
    }

    private func extract(_ p: ZipPlan) async throws -> Outcome {
        let fm = FileManager()
        guard (try? FileMark.of(p.archive)) == p.archiveMark else { throw CoreError.changedSinceReview(p.archive.path) }
        let staging = fm.temporaryDirectory.appendingPathComponent("krycommander-\(UUID().uuidString)")
        try fs(staging.path) { try fm.createDirectory(at: staging, withIntermediateDirectories: false) }
        var created: [URL] = []
        do {
            if p.format == .zip { try await run(.extract(archive: p.archive, members: p.members, into: staging)) }
            else { try await run(ArchiveCommand.extract(archive: p.archive, members: p.members, into: staging)) }
            // Nothing is published before the staging folder passes the lstat walk (symlinks, hard links, FIFOs, escapes).
            try SafeExtract.validate(staging: staging, outputs: p.outputs)
            for t in p.outputs {
                let dest = p.destination.appendingPathComponent(t)
                try fs(dest.path) { try fm.moveItem(at: staging.appendingPathComponent(t), to: dest) }   // no overwrite / merge
                created.append(dest)
                await journal?.record(p.operation.id, .created(dest, try FileMark.of(dest)))
            }
        }
        return Outcome(planID: p.operation.id, status: .completed, created: created)
    }

    private func insert(_ p: ZipPlan) async throws -> Outcome {
        let fm = FileManager()
        let tmp = fm.temporaryDirectory.appendingPathComponent("krycommander-zip-\(UUID().uuidString)")
        let src = tmp.appendingPathComponent("src"), built = tmp.appendingPathComponent("new.zip")
        try fs(tmp.path) { try fm.createDirectory(at: src, withIntermediateDirectories: true) }
        try fs(built.path) { try fm.copyItem(at: p.archive, to: built) }
        // Stage by copy so `zip -y` stores nested symlinks as links instead of following them.
        // shortcut: copies added data into temp (APFS clones on macOS); upgrade to cwd + name mapping if big folders hurt.
        for (name, url) in p.additions {
            try fs(url.path) { try fm.copyItem(at: url, to: src.appendingPathComponent(name)) }
        }
        // shortcut: `zip -r` updates same-named members; leftover children of a replaced folder stay, upgrade with `zip -d` if needed.
        try await run(.insert(archive: built, names: p.members, cwd: src))
        try p.verifyInsert(built)                                   // original untouched until the new archive lists every member
        guard (try? FileMark.of(p.archive)) == p.archiveMark else { throw CoreError.changedSinceReview(p.archive.path) }
        let map = try await trash.trash([p.archive])
        await journal?.record(p.operation.id, .replaced(original: p.archive, trashed: map[p.archive] ?? p.archive))
        try fs(p.archive.path) { try fm.moveItem(at: built, to: p.archive) }
        await journal?.record(p.operation.id, .created(p.archive, try FileMark.of(p.archive)))
        return Outcome(planID: p.operation.id, status: .completed, created: [p.archive], replaced: [p.archive], trashed: [p.archive])
    }
}
