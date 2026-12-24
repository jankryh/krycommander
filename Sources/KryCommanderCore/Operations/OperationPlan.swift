import Foundation

public enum ConflictPolicy: String, Sendable, Codable { case skip, replaceOlder, replaceAll, keepBoth, stopOnConflict }

public enum Resolution: Sendable, Codable, Equatable {
    case create, merge, skip, replace(existing: FileMark), rename(to: String)
}

public struct PlannedNode: Sendable, Codable, Equatable {
    public let source: URL, destination: URL, kind: EntryKind
    public let sourceMark: FileMark, resolution: Resolution
    /// Files: own size. Directories: subtree total. Skipped: 0.
    public let bytes: Int64
    /// Files: 1. Directories: files in subtree. Trash: 1 per top-level item. Skipped: 0.
    public let items: Int
    /// Index of the top-level item this node belongs to.
    public let group: Int
    public init(source: URL, destination: URL, kind: EntryKind, sourceMark: FileMark, resolution: Resolution,
                bytes: Int64, items: Int, group: Int) {
        self.source = source; self.destination = destination; self.kind = kind; self.sourceMark = sourceMark
        self.resolution = resolution; self.bytes = bytes; self.items = items; self.group = group
    }
}

public enum OperationKind: String, Sendable, Codable {
    case copy, move, trash, rename, newFolder, clone, zipCreate, zipExtract, zipInsert, undo
}
public enum MoveStrategy: String, Sendable, Codable { case rename, copyVerifyTrash }
public struct Totals: Sendable, Codable, Equatable {
    public var items: Int, bytes: Int64
    public init(items: Int = 0, bytes: Int64 = 0) { self.items = items; self.bytes = bytes }
}

public struct OperationPlan: Sendable, Codable, Identifiable {
    public let id: UUID, kind: OperationKind, policy: ConflictPolicy
    public let destinationFolder: URL?
    public let topLevel: [PlannedNode]     // what the review sheet lists
    public let nodes: [PlannedNode]        // full tree incl. nested
    public let strategy: MoveStrategy?
    public let totals: Totals

    public init(kind: OperationKind, policy: ConflictPolicy, destinationFolder: URL?, topLevel: [PlannedNode],
                nodes: [PlannedNode], strategy: MoveStrategy?) {
        id = UUID(); self.kind = kind; self.policy = policy; self.destinationFolder = destinationFolder
        self.topLevel = topLevel; self.nodes = nodes; self.strategy = strategy
        var t = Totals()
        for n in topLevel where n.resolution != .skip { t.items += n.items; t.bytes += n.bytes }
        totals = t
    }

    public var conflicts: [PlannedNode] { nodes.filter { $0.resolution != .create } }
    /// First few conflicts for the review sheet (full list = `conflicts`).
    public var conflictExamples: [PlannedNode] { Array(conflicts.prefix(5)) }
    /// Replacements whose destination is newer than the source ("N newer files will be replaced").
    public var newerReplacedCount: Int {
        nodes.filter { if case .replace(let m) = $0.resolution { return m.modified > $0.sourceMark.modified }; return false }.count
    }
}

public enum Effect: Sendable, Codable, Equatable {
    case created(URL, FileMark), moved(from: URL, to: URL, FileMark), trashed(original: URL, trashed: URL)
    case replaced(original: URL, trashed: URL), createdFolder(URL), removedEmptyFolder(URL), partial(URL)
}

public struct Outcome: Sendable, Codable {
    public enum Status: String, Sendable, Codable { case completed, cancelled, failed }
    public let planID: UUID, status: Status
    public let created, replaced, merged, skipped, trashed, kept, partial: [URL]
    public let error: CoreError?
    public init(planID: UUID, status: Status, created: [URL] = [], replaced: [URL] = [], merged: [URL] = [],
                skipped: [URL] = [], trashed: [URL] = [], kept: [URL] = [], partial: [URL] = [],
                error: CoreError? = nil) {
        self.planID = planID; self.status = status; self.created = created; self.replaced = replaced
        self.merged = merged; self.skipped = skipped; self.trashed = trashed; self.kept = kept
        self.partial = partial; self.error = error
    }
}
