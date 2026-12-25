import Foundation

/// Branch view copy and move: the items come from different subfolders and land in the same relative subfolder of
/// the target (`sub/a.txt` and `other/a.txt` never collide). Missing target folders are planned as folder nodes.
extension Planner {
    public func copy(branch entries: [Entry], into dest: URL, policy: ConflictPolicy) throws(CoreError) -> OperationPlan {
        try branchTransfer(.copy, entries, into: dest, policy: policy)
    }

    public func move(branch entries: [Entry], into dest: URL, policy: ConflictPolicy) throws(CoreError) -> OperationPlan {
        try branchTransfer(.move, entries, into: dest, policy: policy)
    }

    private func branchTransfer(_ kind: OperationKind, _ entries: [Entry], into dest0: URL,
                                policy: ConflictPolicy) throws(CoreError) -> OperationPlan {
        let dest = dest0.resolvingSymlinksInPath()
        guard try FileInfo.read(dest).kind == .directory else { throw .typeMismatch(dest.path) }
        var seen = Set<String>()
        let items = entries.filter { seen.insert($0.url.standardizedFileURL.path).inserted }
        if items.isEmpty { throw .noOp }
        var strategy: MoveStrategy?
        if kind == .move {
            strategy = .rename
            let dv = try volumes.volumeID(of: dest)
            for e in items where try volumes.volumeID(of: e.url) != dv { strategy = .copyVerifyTrash }
        }
        var takenIn: [String: Set<String>] = [:], dirsPlanned = Set<String>()
        var nodes: [PlannedNode] = [], top: [PlannedNode] = []
        for e in items {
            let info = try FileInfo.read(e.url)
            var parent = dest
            var chain: [PlannedNode] = []
            for comp in e.relativeDir.split(separator: "/") {
                parent = parent.appendingPathComponent(String(comp))
                let existing = try? FileInfo.read(parent)
                if let ex = existing, ex.kind != .directory { throw ex.kind == .symlink ? .symlinkAtDestination(parent.path) : .typeMismatch(parent.path) }
                let fresh = existing == nil && dirsPlanned.insert(parent.path).inserted
                // `.none` source mark: the source folder changes while earlier items leave it, so it is never re-checked.
                chain.append(PlannedNode(source: e.url.deletingLastPathComponent(), destination: parent, kind: .directory,
                                         sourceMark: .none, resolution: fresh ? .create : .merge, bytes: 0, items: 0, group: top.count))
            }
            let selfCopy = FileIdentity.isSelfCopy(source: e.url, into: parent, as: nil, identity: identity)
            if selfCopy, kind == .move { continue }
            let key = parent.standardizedFileURL.path
            if takenIn[key] == nil { takenIn[key] = ConflictResolver.foldedNames(in: parent) }
            if selfCopy, policy == .stopOnConflict { throw .selfTarget(Naming.uniqueName(e.name, folded: takenIn[key]!)) }
            let resolver = ConflictResolver(policy: selfCopy ? .keepBoth : policy, identity: identity)
            var own: [PlannedNode] = []
            try resolver.place(e.url, info, into: parent, name: e.name, taken: &takenIn[key]!, group: top.count, fresh: false, nodes: &own)
            nodes += chain + own
            top.append(own[0])
        }
        if top.isEmpty { throw .noOp }
        return OperationPlan(kind: kind, policy: policy, destinationFolder: dest, topLevel: top, nodes: nodes, strategy: strategy, isBranch: true,
                             cloneCopy: cloneable(kind, items.map(\.url), into: dest))
    }
}
