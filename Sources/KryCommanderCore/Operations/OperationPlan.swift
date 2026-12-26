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
    case copy, move, trash, rename, batchRename, newFolder, clone, zipCreate, zipExtract, zipInsert, undo
    case split, join   // 1.5
    // 1.5: SFTP (journaled for history, never undoable except the local copy of a download)
    case remoteDownload, remoteUpload, remoteRename, remoteNewFolder, remoteDelete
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
    /// Branch-view copy/move: the relative subfolders are recreated, `replan` keeps them.
    public let isBranch: Bool
    /// Copy within one clone-capable volume: the copier asks for copy-on-write clones (instant, best effort, falls back to a normal copy).
    public let cloneCopy: Bool

    public init(kind: OperationKind, policy: ConflictPolicy, destinationFolder: URL?, topLevel: [PlannedNode],
                nodes: [PlannedNode], strategy: MoveStrategy?, isBranch: Bool = false, cloneCopy: Bool = false) {
        self.isBranch = isBranch
        self.cloneCopy = cloneCopy && (kind == .copy || kind == .clone)   // a move never clones
        id = UUID(); self.kind = kind; self.policy = policy; self.destinationFolder = destinationFolder
        self.topLevel = topLevel; self.nodes = nodes; self.strategy = strategy
        var t = Totals()
        for n in topLevel where n.resolution != .skip { t.items += n.items; t.bytes += n.bytes }
        totals = t
    }

    /// Plans written before 1.4 have no `isBranch` key.
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); kind = try c.decode(OperationKind.self, forKey: .kind)
        policy = try c.decode(ConflictPolicy.self, forKey: .policy)
        destinationFolder = try c.decodeIfPresent(URL.self, forKey: .destinationFolder)
        topLevel = try c.decode([PlannedNode].self, forKey: .topLevel); nodes = try c.decode([PlannedNode].self, forKey: .nodes)
        strategy = try c.decodeIfPresent(MoveStrategy.self, forKey: .strategy); totals = try c.decode(Totals.self, forKey: .totals)
        isBranch = try c.decodeIfPresent(Bool.self, forKey: .isBranch) ?? false
        cloneCopy = try c.decodeIfPresent(Bool.self, forKey: .cloneCopy) ?? false
    }

    /// A branch plan's merge into an existing folder is not a conflict by itself, only its files are.
    public var conflicts: [PlannedNode] { nodes.filter { $0.resolution != .create && !(isBranch && $0.kind == .directory && $0.resolution == .merge) } }
    /// First few conflicts for the review sheet (full list = `conflicts`).
    public var conflictExamples: [PlannedNode] { Array(conflicts.prefix(5)) }
    /// Replacements whose destination is newer than the source ("N newer files will be replaced").
    public var newerReplacedCount: Int {
        nodes.filter { if case .replace(let m) = $0.resolution { return m.modified > $0.sourceMark.modified }; return false }.count
    }
}

/// One top-level item that failed while the rest of the job went on (ADR 0007).
public struct ItemFailure: Sendable, Codable, Equatable {
    public let node: PlannedNode, error: CoreError
    /// Set when only the final Trash step of a move failed (the copy is done and journaled): retry trashes just these.
    public let trashOnly: [PlannedNode]?
    public init(node: PlannedNode, error: CoreError, trashOnly: [PlannedNode]? = nil) {
        self.node = node; self.error = error; self.trashOnly = trashOnly
    }
}

extension OperationPlan {
    /// A plan with only the failed items (same reviewed nodes and marks). Their parent folders that this plan creates become `.merge`.
    public func retrying(_ failures: [ItemFailure]) -> OperationPlan {
        let groups = Array(Set(failures.map(\.node.group))).sorted()
        var top: [PlannedNode] = [], all: [PlannedNode] = []
        for (new, g) in groups.enumerated() {
            let failed = failures.map(\.node).filter { $0.group == g }
            func isAncestor(_ d: PlannedNode) -> Bool {
                d.kind == .directory && failed.contains { $0 != d && $0.destination.path.hasPrefix(d.destination.path + "/") }
            }
            let wholeGroup = failed.contains { f in topLevel.contains { $0 == f } }   // re-check failed before anything ran: redo the group
            var keep: [PlannedNode] = []
            for n in nodes where n.group == g {
                if wholeGroup || failed.contains(n) { keep.append(n) }
                else if isAncestor(n) {
                    keep.append(PlannedNode(source: n.source, destination: n.destination, kind: n.kind, sourceMark: n.sourceMark,
                                            resolution: .merge, bytes: n.bytes, items: n.items, group: g))
                }
            }
            let bytes = wholeGroup ? topLevel.first { $0.group == g }?.bytes ?? 0 : failed.reduce(Int64(0)) { $0 + $1.bytes }
            let items = wholeGroup ? topLevel.first { $0.group == g }?.items ?? 0 : failed.reduce(0) { $0 + $1.items }
            let regroup = keep.map {
                PlannedNode(source: $0.source, destination: $0.destination, kind: $0.kind, sourceMark: $0.sourceMark,
                            resolution: $0.resolution, bytes: $0.bytes, items: $0.items, group: new)
            }
            all += regroup
            if let t = regroup.first(where: { n in topLevel.contains { $0.group == g && $0.source == n.source } }) {
                top.append(PlannedNode(source: t.source, destination: t.destination, kind: t.kind, sourceMark: t.sourceMark,
                                       resolution: t.resolution, bytes: bytes, items: items, group: new))
            }
        }
        return OperationPlan(kind: kind, policy: policy, destinationFolder: destinationFolder, topLevel: top, nodes: all, strategy: strategy, isBranch: isBranch, cloneCopy: cloneCopy)
    }
}

public enum Effect: Sendable, Codable, Equatable {
    case created(URL, FileMark), moved(from: URL, to: URL, FileMark), trashed(original: URL, trashed: URL)
    case replaced(original: URL, trashed: URL), createdFolder(URL), removedEmptyFolder(URL), partial(URL)
    /// A change on a server (`kind`: upload, overwrite, rename, mkdir, delete). History only: it cannot be undone.
    case remote(kind: String, server: String, path: String)
}

public struct Outcome: Sendable, Codable {
    public enum Status: String, Sendable, Codable { case completed, cancelled, failed }
    public let planID: UUID, status: Status
    public let created, replaced, merged, skipped, trashed, kept, partial: [URL]
    public let error: CoreError?
    public let failures: [ItemFailure]
    public init(planID: UUID, status: Status, created: [URL] = [], replaced: [URL] = [], merged: [URL] = [],
                skipped: [URL] = [], trashed: [URL] = [], kept: [URL] = [], partial: [URL] = [],
                error: CoreError? = nil, failures: [ItemFailure] = []) {
        self.failures = failures
        self.planID = planID; self.status = status; self.created = created; self.replaced = replaced
        self.merged = merged; self.skipped = skipped; self.trashed = trashed; self.kept = kept
        self.partial = partial; self.error = error
    }
}
