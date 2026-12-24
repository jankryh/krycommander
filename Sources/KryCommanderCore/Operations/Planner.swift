import Foundation

public struct Planner: Sendable {
    let volumes: any VolumeResolver
    var identity: @Sendable (URL) -> FileID? = FileIdentity.read
    public init(volumes: any VolumeResolver = DeviceVolumeResolver()) { self.volumes = volumes }

    // MARK: copy / move

    public func copy(_ sources: [URL], into: URL, policy: ConflictPolicy) throws(CoreError) -> OperationPlan {
        try transfer(.copy, sources, into: into, policy: policy)
    }

    public func move(_ sources: [URL], into: URL, policy: ConflictPolicy) throws(CoreError) -> OperationPlan {
        try transfer(.move, sources, into: into, policy: policy)
    }

    private func transfer(_ kind: OperationKind, _ sources: [URL], into dest: URL, policy: ConflictPolicy,
                          names: [String: String] = [:]) throws(CoreError) -> OperationPlan {
        let dest = dest.resolvingSymlinksInPath()   // symlinked destination (/tmp, aliases) resolves to its target
        let destInfo = try FileInfo.read(dest)
        guard destInfo.kind == .directory else { throw .typeMismatch(dest.path) }
        let srcs = try dedupe(sources)
        if srcs.isEmpty { throw .noOp }
        let destPath = dest.standardizedFileURL.path
        for s in srcs {
            // Resolve the parent only: a source that is itself a symlink is copied as a link, not followed.
            let sp = s.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(s.lastPathComponent).path
            if destPath == sp || destPath.hasPrefix(sp + "/") { throw .destinationInsideSource(sp) }
            if kind == .move, (sp as NSString).deletingLastPathComponent == destPath { throw .noOp }
            // Identity (casefold APFS): a dest ancestor that IS the source, or a move back into the own folder (M1-AC-35).
            // shortcut: one lstat per dest ancestor per source, no cache; upgrade if selections get huge.
            if let sid = identity(s) {
                var a = dest
                while true {
                    if identity(a) == sid { throw .destinationInsideSource(sp) }
                    let up = a.deletingLastPathComponent()
                    if up.path == a.path { break }
                    a = up
                }
            }
            if kind == .move, FileIdentity.isSelfCopy(source: s, into: dest, as: nil, identity: identity) { throw .noOp }
        }
        var strategy: MoveStrategy?
        if kind == .move {
            strategy = .rename
            let dv = try volumes.volumeID(of: dest)
            for s in srcs where try volumes.volumeID(of: s) != dv { strategy = .copyVerifyTrash }
        }
        let resolver = ConflictResolver(policy: policy, identity: identity)
        var taken = ConflictResolver.foldedNames(in: dest)
        var nodes: [PlannedNode] = [], top: [PlannedNode] = []
        for (g, s) in srcs.enumerated() {
            let before = nodes.count
            // Copy onto itself must never trash/replace the source: plan it as keep-both ("duplicate").
            let name = names[s.path] ?? s.lastPathComponent
            let selfCopy = FileIdentity.isSelfCopy(source: s, into: dest, as: name, identity: identity)
            // stopOnConflict asks (M1-AC-34): overwrite is impossible (source == destination), so only rename or cancel.
            if selfCopy, kind == .copy, policy == .stopOnConflict { throw .selfTarget(Naming.uniqueName(name, folded: taken)) }
            let r = selfCopy ? ConflictResolver(policy: .keepBoth, identity: identity) : resolver
            try r.place(s, try FileInfo.read(s), into: dest, name: name,
                               taken: &taken, group: g, fresh: false, nodes: &nodes)
            top.append(summary(nodes[before...]))
        }
        return OperationPlan(kind: kind, policy: policy, destinationFolder: dest, topLevel: top, nodes: nodes,
                             strategy: strategy)
    }

    /// One copy plan with a destination folder per source (folder sync). Every destination folder must exist and lie under `root`;
    /// conflicts follow `policy`. A source that already IS its destination (same identity) is refused.
    public func copy(pairs: [(source: URL, folder: URL)], root: URL, policy: ConflictPolicy) throws(CoreError) -> OperationPlan {
        if pairs.isEmpty { throw .noOp }
        let resolver = ConflictResolver(policy: policy, identity: identity)
        var takenIn: [String: Set<String>] = [:]
        var nodes: [PlannedNode] = [], top: [PlannedNode] = []
        for (g, p) in pairs.enumerated() {
            guard try FileInfo.read(p.folder).kind == .directory else { throw .typeMismatch(p.folder.path) }
            if FileIdentity.isSelfCopy(source: p.source, into: p.folder, as: nil, identity: identity) { throw .selfTarget(p.source.lastPathComponent) }
            let key = p.folder.standardizedFileURL.path
            if takenIn[key] == nil { takenIn[key] = ConflictResolver.foldedNames(in: p.folder) }
            let before = nodes.count
            try resolver.place(p.source, try FileInfo.read(p.source), into: p.folder, name: p.source.lastPathComponent,
                               taken: &takenIn[key]!, group: g, fresh: false, nodes: &nodes)
            top.append(summary(nodes[before...]))
        }
        return OperationPlan(kind: .copy, policy: policy, destinationFolder: root, topLevel: top, nodes: nodes, strategy: nil)
    }

    /// Top-level node of a group with subtree totals.
    private func summary(_ group: ArraySlice<PlannedNode>) -> PlannedNode {
        let h = group.first!
        return PlannedNode(source: h.source, destination: h.destination, kind: h.kind, sourceMark: h.sourceMark,
                           resolution: h.resolution, bytes: group.reduce(0) { $0 + $1.bytes },
                           items: group.reduce(0) { $0 + $1.items }, group: h.group)
    }

    /// Drops sources nested under another selected source and exact duplicates; checks existence.
    private func dedupe(_ sources: [URL]) throws(CoreError) -> [URL] {
        var seen = Set<String>(), uniq: [URL] = []
        for s in sources {
            _ = try FileInfo.read(s)
            if seen.insert(s.standardizedFileURL.path).inserted { uniq.append(s) }
        }
        // Ancestor lookup in a set: O(n * depth) instead of O(n^2) over all selected paths.
        let paths = Set(uniq.map { $0.standardizedFileURL.path })
        return uniq.filter { u in
            var a = (u.standardizedFileURL.path as NSString).deletingLastPathComponent
            while a.count > 1 {
                if paths.contains(a) { return false }
                a = (a as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    // MARK: trash

    public func trash(_ sources: [URL]) throws(CoreError) -> OperationPlan {
        let srcs = try dedupe(sources)
        if srcs.isEmpty { throw .noOp }
        var top: [PlannedNode] = []
        for (g, s) in srcs.enumerated() {
            let info = try FileInfo.read(s)
            let (items, bytes) = info.kind == .directory ? subtree(s) : (1, info.mark.size)
            top.append(PlannedNode(source: s, destination: s, kind: info.kind, sourceMark: info.mark,
                                   resolution: .create, bytes: bytes, items: max(items, 1), group: g))
        }
        return OperationPlan(kind: .trash, policy: .stopOnConflict, destinationFolder: nil, topLevel: top,
                             nodes: top, strategy: nil)
    }

    private func subtree(_ dir: URL) -> (Int, Int64) {
        var items = 0, bytes: Int64 = 0
        let fm = FileManager()
        for n in (try? fm.subpathsOfDirectory(atPath: dir.path)) ?? [] {
            if let i = try? FileInfo.read(dir.appendingPathComponent(n)), i.kind != .directory {
                items += 1; bytes += i.mark.size
            }
        }
        return (items, bytes)
    }

    // MARK: rename / new folder / clone

    public func rename(_ item: URL, to name: String) throws(CoreError) -> OperationPlan {
        let info = try FileInfo.read(item)
        let parent = item.deletingLastPathComponent()
        var others = Set(((try? FileManager().contentsOfDirectory(atPath: parent.path)) ?? []))
        others.remove(item.lastPathComponent)
        try Naming.validate(name, existing: others)
        if name == item.lastPathComponent { throw .noOp }
        let node = PlannedNode(source: item, destination: parent.appendingPathComponent(name), kind: info.kind,
                               sourceMark: info.mark, resolution: .rename(to: name), bytes: 0, items: 1, group: 0)
        return OperationPlan(kind: .rename, policy: .stopOnConflict, destinationFolder: parent, topLevel: [node],
                             nodes: [node], strategy: .rename)
    }

    /// One plan for many renames inside one folder. Names may take each other's place (a→b, b→a), the executor orders that.
    /// Refuses invalid names, duplicates in the batch and clashes with items that are not renamed.
    public func batchRename(_ pairs: [(URL, String)]) throws(CoreError) -> OperationPlan {
        guard let first = pairs.first else { throw .noOp }
        let parent = first.0.deletingLastPathComponent()
        let sources = Set(pairs.map { $0.0.lastPathComponent })
        guard sources.count == pairs.count, pairs.allSatisfy({ $0.0.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL }) else {
            throw .unsupported("batchRename")
        }
        var taken = Set(((try? FileManager().contentsOfDirectory(atPath: parent.path)) ?? []).filter { !sources.contains($0) }.map(Naming.foldCaseNFC))
        var nodes: [PlannedNode] = []
        for (g, (url, name)) in pairs.enumerated() {
            let info = try FileInfo.read(url)
            try Naming.validate(name, existing: [])
            if !taken.insert(Naming.foldCaseNFC(name)).inserted { throw .alreadyExists(name) }
            nodes.append(PlannedNode(source: url, destination: parent.appendingPathComponent(name), kind: info.kind, sourceMark: info.mark,
                                     resolution: .rename(to: name), bytes: 0, items: 1, group: g))
        }
        return OperationPlan(kind: .batchRename, policy: .stopOnConflict, destinationFolder: parent, topLevel: nodes, nodes: nodes, strategy: .rename)
    }

    public func newFolder(in folder: URL, name: String) throws(CoreError) -> OperationPlan {
        guard try FileInfo.read(folder).kind == .directory else { throw .typeMismatch(folder.path) }
        let existing = Set(((try? FileManager().contentsOfDirectory(atPath: folder.path)) ?? []))
        try Naming.validate(name, existing: existing)
        let node = PlannedNode(source: folder, destination: folder.appendingPathComponent(name), kind: .directory,
                               sourceMark: .none, resolution: .create, bytes: 0, items: 1, group: 0)
        return OperationPlan(kind: .newFolder, policy: .stopOnConflict, destinationFolder: folder, topLevel: [node],
                             nodes: [node], strategy: nil)
    }

    /// Clone = Copy plan into the same folder under a new name (`nil` = computed by `Naming.cloneName`).
    public func clone(_ item: URL, as name: String?) throws(CoreError) -> OperationPlan {
        let parent = item.deletingLastPathComponent()
        let existing = Set(((try? FileManager().contentsOfDirectory(atPath: parent.path)) ?? []))
        let target = name ?? Naming.cloneName(item.lastPathComponent, existing: existing)
        try Naming.validate(target, existing: existing)
        let p = try transfer(.copy, [item], into: parent, policy: .stopOnConflict, names: [item.path: target])
        return OperationPlan(kind: .clone, policy: p.policy, destinationFolder: parent, topLevel: p.topLevel,
                             nodes: p.nodes, strategy: nil)
    }

    /// Copy of one item into its own folder under the name the user picked after `.selfTarget` (M1-AC-34).
    public func copy(_ source: URL, intoItsFolderAs name: String) throws(CoreError) -> OperationPlan {
        let parent = source.deletingLastPathComponent()
        try Naming.validate(name, existing: Set((try? FileManager().contentsOfDirectory(atPath: parent.path)) ?? []))
        return try transfer(.copy, [source], into: parent, policy: .stopOnConflict, names: [source.path: name])
    }

    /// New plan for the same operation with another policy (review-sheet policy picker).
    public func replan(_ plan: OperationPlan, policy: ConflictPolicy) throws(CoreError) -> OperationPlan {
        let srcs = plan.topLevel.map(\.source)
        switch plan.kind {
        case .copy: return try copy(srcs, into: plan.destinationFolder!, policy: policy)
        case .move: return try move(srcs, into: plan.destinationFolder!, policy: policy)
        default: throw .unsupported(plan.kind.rawValue)
        }
    }
}

extension VolumeResolver {
    func volumeID(of url: URL) throws(CoreError) -> UInt64 {
        do { return try volume(of: url) } catch { throw CoreError.from(error, path: url.path) }
    }
}
