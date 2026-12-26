import Foundation

/// One journaled operation: start line + effect lines + optional end line (nil status = interrupted).
public struct OperationRecord: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let kind: OperationKind
    public let started: Date
    public let undoOf: UUID?
    public let batchID: UUID?
    public let items: [String]
    public internal(set) var effects: [Effect]
    public internal(set) var status: Outcome.Status?
}

/// Append-only JSONL journal. Recorded effects are what undo trusts.
public actor Journal: JournalSink {
    public static let maxOperations = 1_000

    private struct Start: Codable { let kind: OperationKind, date: Date, undoOf: UUID?, items: [String], batch: UUID? }
    private struct End: Codable { let status: Outcome.Status }
    private struct Line: Codable { let op: UUID, start: Start?, effect: Effect?, end: End? }

    private let file: URL
    private let clock: any Clock
    private var cache: [OperationRecord] = []
    public private(set) var malformedLines = 0

    /// Reads the existing file, skips (and counts) malformed lines, prunes to the newest 1,000 operations.
    public init(directory: URL, clock: any Clock = SystemClock()) throws {
        try FileManager().createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("journal.jsonl")
        self.clock = clock
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if let last = text.utf8.last, last != 0x0A {     // torn last line: terminate it so the next record starts on its own line
            let h = try FileHandle(forWritingTo: file); defer { try? h.close() }
            _ = try h.seekToEnd(); try h.write(contentsOf: Data("\n".utf8))
        }
        var records: [UUID: OperationRecord] = [:], order: [UUID] = [], raw: [(UUID, String)] = [], bad = 0
        let dec = JSONDecoder()
        for l in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let line = try? dec.decode(Line.self, from: Data(l.utf8)) else { bad += 1; continue }
            if let s = line.start {
                if records[line.op] == nil { order.append(line.op) }
                records[line.op] = OperationRecord(id: line.op, kind: s.kind, started: s.date, undoOf: s.undoOf, batchID: s.batch,
                                                   items: s.items, effects: [], status: nil)
            } else if records[line.op] != nil {
                if let e = line.effect { records[line.op]!.effects.append(e) }
                if let e = line.end { records[line.op]!.status = e.status }
            } else { bad += 1; continue }                       // effect/end of an unknown operation
            raw.append((line.op, String(l)))
        }
        malformedLines = bad
        if order.count > Self.maxOperations {
            let keep = Set(order.suffix(Self.maxOperations))
            order = Array(order.suffix(Self.maxOperations))
            let kept = raw.filter { keep.contains($0.0) }.map(\.1).joined(separator: "\n") + "\n"
            try Data(kept.utf8).write(to: file, options: .atomic)
        }
        cache = order.compactMap { records[$0] }
    }

    public func records() -> [OperationRecord] { cache }
    public func record(id: UUID) -> OperationRecord? { cache.first { $0.id == id } }

    // MARK: JournalSink

    public func begin(_ plan: OperationPlan) { begin(plan, batch: nil) }
    /// `batch` ties the steps of one AI proposal together (M4-AC-08).
    public func begin(_ plan: OperationPlan, batch: UUID?) {
        start(id: plan.id, kind: plan.kind, undoOf: nil, batch: batch, items: plan.topLevel.map(\.source.path))
    }
    public func record(_ planID: UUID, _ effect: Effect) { appendEffect(planID, effect) }
    /// A remote operation has no `OperationPlan`: its id and the display names of its items are enough for the history.
    public func beginRemote(id: UUID, kind: RemoteKind, items: [String]) {
        let k: OperationKind = switch kind { case .download: .remoteDownload; case .upload: .remoteUpload; case .rename: .remoteRename; case .mkdir: .remoteNewFolder; case .delete: .remoteDelete }
        start(id: id, kind: k, undoOf: nil, batch: nil, items: items)
    }
    public func end(_ outcome: Outcome) { finish(outcome.planID, outcome.status) }

    // MARK: undo operations (no OperationPlan)

    public func beginUndo(id: UUID, of target: UUID, items: [String]) {
        start(id: id, kind: .undo, undoOf: target, batch: nil, items: items)
    }
    public func finish(_ id: UUID, _ status: Outcome.Status) {
        guard let i = cache.firstIndex(where: { $0.id == id }) else { return }
        cache[i].status = status
        append(Line(op: id, start: nil, effect: nil, end: End(status: status)))
    }

    private func start(id: UUID, kind: OperationKind, undoOf: UUID?, batch: UUID?, items: [String]) {
        let s = Start(kind: kind, date: clock.now(), undoOf: undoOf, items: items, batch: batch)
        cache.append(OperationRecord(id: id, kind: kind, started: s.date, undoOf: undoOf, batchID: batch, items: items, effects: [], status: nil))
        append(Line(op: id, start: s, effect: nil, end: nil))
    }

    private func appendEffect(_ id: UUID, _ e: Effect) {
        guard let i = cache.firstIndex(where: { $0.id == id }) else { return }
        cache[i].effects.append(e)
        append(Line(op: id, start: nil, effect: e, end: nil))
    }

    private func append(_ line: Line) {
        guard var data = try? JSONEncoder().encode(line) else { return }
        data.append(0x0A)
        if !FileManager().fileExists(atPath: file.path) { _ = FileManager().createFile(atPath: file.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: file) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data)
    }
}
