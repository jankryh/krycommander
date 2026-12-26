import Foundation

/// Runs a `RemotePlan` step by step through an injected transport (ADR 0009). The only executor of `RemotePlan`.
/// Downloads land in a staging folder, pass `SafeExtract.validate` and are then published without overwriting;
/// uploads go to `.<name>.kcpart` and are renamed. A failing item never stops the job (ADR 0007). Remote changes are
/// journaled for history; they are not undoable.
public struct RemoteExecutor: Sendable {
    let transport: any RemoteTransport
    let trash: any Trash
    let journal: Journal?
    let gate: PauseGate?
    public init(transport: any RemoteTransport, trash: any Trash, journal: Journal? = nil, gate: PauseGate? = nil) {
        self.transport = transport; self.trash = trash; self.journal = journal; self.gate = gate
    }

    public func execute(_ plan: RemotePlan, progress: @escaping @Sendable (OperationProgress) -> Void = { _ in }) async -> Outcome {
        await journal?.beginRemote(id: plan.id, kind: plan.kind, items: plan.items)
        var prog = OperationProgress(totalItems: plan.totals.items, totalBytes: plan.totals.bytes, started: Date())
        progress(prog)
        var failed: [Int: CoreError] = [:], created: [URL] = [], replaced: [URL] = [], skipped: [URL] = []
        var status = Outcome.Status.completed, fatal: CoreError?
        let fm = FileManager()
        do {
            if let s = plan.staging { try fs(s.path) { try fm.createDirectory(at: s, withIntermediateDirectories: true) } }
            for step in plan.steps where failed[step.group] == nil {
                gate?.waitIfPaused()
                try Task.checkCancellation()
                do {
                    switch step.kind {
                    case .localFolder(let u): try fs(u.path) { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
                    case .download(let r, let l, let bytes):
                        try await run([.get(remote: r.path, local: l.path)], path: r.path)
                        prog.doneItems += 1; prog.doneBytes += bytes; prog.current = l; progress(prog)
                    case .remoteFolder(let p):
                        try await run([.mkdir(p.path)], path: p.path); await note(plan, "mkdir", p)
                    case .upload(let local, let part, let final, let bytes, let replacing):
                        do {
                            try await run([.put(local: local.path, remote: part.path)] + (replacing ? [.rm(final.path)] : []) + [.rename(part.path, final.path)], path: final.path)
                        } catch {
                            // one `rm` of the half-written part, also after Cancel (a fresh task, the current one is cancelled)
                            let t = transport
                            await Task.detached { try? await t.run([.rm(part.path)]) }.value
                            throw error
                        }
                        await note(plan, replacing ? "overwrite" : "upload", final)
                        prog.doneItems += 1; prog.doneBytes += bytes; prog.current = local; progress(prog)
                    case .rename(let a, let b): try await run([.rename(a.path, b.path)], path: a.path); await note(plan, "rename", b)
                    case .remove(let p, let bytes):
                        try await run([.rm(p.path)], path: p.path); await note(plan, "delete", p)
                        prog.doneItems += 1; prog.doneBytes += bytes; progress(prog)
                    case .removeFolder(let p): try await run([.rmdir(p.path)], path: p.path); await note(plan, "delete", p)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { failed[step.group] = coreError(error, step) }
            }
            if let staging = plan.staging, plan.kind == .download {
                let outputs = plan.publish.filter { failed[$0.group] == nil && $0.resolution != .skip }
                try SafeExtract.validate(staging: staging, outputs: outputs.map(\.stagedName))
                try await publish(plan, outputs, staging: staging, created: &created, replaced: &replaced)
                skipped = plan.publish.filter { $0.resolution == .skip }.compactMap { plan.destinationFolder?.appendingPathComponent($0.stagedName) }
            }
        } catch is CancellationError { status = .cancelled }
        catch { status = .failed; fatal = (error as? CoreError) ?? .io(path: plan.staging?.path ?? "", message: error.localizedDescription) }
        // The staging folder never stays behind: what is left in it (a half-written file, an unpublished folder) goes to the Trash.
        if let s = plan.staging, fm.fileExists(atPath: s.path) { _ = try? await trash.trash([s]) }
        let failures = failed.keys.sorted().map { g in
            ItemFailure(node: PlannedNode(source: URL(fileURLWithPath: "/" + (g < plan.items.count ? plan.items[g] : "")), destination: plan.destinationFolder ?? URL(fileURLWithPath: "/"),
                                          kind: .file, sourceMark: .none, resolution: .create, bytes: 0, items: 1, group: g), error: failed[g]!)
        }
        let out = Outcome(planID: plan.id, status: status, created: created, replaced: replaced, skipped: skipped, error: fatal, failures: failures)
        await journal?.end(out)
        return out
    }

    private func run(_ c: [SFTPCommand], path: String) async throws {
        do { try await transport.run(c) }
        catch let e as SSHFailure { throw e }
        catch is CancellationError { throw CancellationError() }
        catch let e as CoreError { throw e }
        catch { throw CoreError.io(path: path, message: error.localizedDescription) }
    }

    private func coreError(_ e: any Error, _ step: RemoteStep) -> CoreError {
        if let c = e as? CoreError { return c }
        if let f = e as? SSHFailure {
            switch f.error {
            case .noSuchFile: return .notFound(f.path)
            case .permissionDenied: return .permissionDenied(f.path)
            default: return .io(path: f.path, message: f.error.detail ?? f.error.localizationKey)
            }
        }
        return .io(path: "", message: e.localizedDescription)
    }

    private func note(_ plan: RemotePlan, _ what: String, _ p: RemotePath) async {
        await journal?.record(plan.id, .remote(kind: what, server: plan.server.display, path: p.path))
    }

    /// Moves the staged top-level items next to the user's files: never over an existing name (a `replace` sends the old item to the Trash first).
    private func publish(_ plan: RemotePlan, _ outputs: [RemotePublish], staging: URL, created: inout [URL], replaced: inout [URL]) async throws {
        guard let dest = plan.destinationFolder else { return }
        let fm = FileManager()
        for o in outputs {
            let target = dest.appendingPathComponent(o.finalName)
            if case .replace(let mark) = o.resolution {
                guard (try? FileMark.of(target)) == mark else { throw CoreError.changedSinceReview(target.path) }
                let map = try await trash.trash([target])
                await journal?.record(plan.id, .replaced(original: target, trashed: map[target] ?? target)); replaced.append(target)
            }
            try fs(target.path) { try fm.moveItem(at: staging.appendingPathComponent(o.stagedName), to: target) }   // fails when the name appeared meanwhile
            created.append(target)
            await journal?.record(plan.id, .created(target, try FileMark.of(target)))
        }
    }
}

extension Job {
    /// A remote plan as a queue job (ADR 0007). The queue adapter is the only place that builds a `RemoteExecutor`.
    public static func remote(_ plan: RemotePlan, title: String, transport: any RemoteTransport, trash: any Trash, journal: Journal?) -> Job {
        Job(title: title) { gate, progress in
            await RemoteExecutor(transport: transport, trash: trash, journal: journal, gate: gate).execute(plan, progress: progress)
        }
    }
}
