import Foundation

/// Turns "put this source tree at this destination" into planned nodes for one conflict policy.
/// Pure planning: reads the disk, never writes. Parents are appended before their children.
struct ConflictResolver {
    let policy: ConflictPolicy
    var identity: (URL) -> FileID? = FileIdentity.read

    static func foldedNames(in folder: URL) -> Set<String> {
        Set(((try? FileManager().contentsOfDirectory(atPath: folder.path)) ?? []).map(FileInfo.fold))
    }

    /// `taken` = folded names already used in `parent` (disk + targets planned earlier); updated here.
    /// `fresh` = the parent is itself new, so nothing can conflict below it.
    func place(_ src: URL, _ info: FileInfo, into parent: URL, name: String, taken: inout Set<String>,
               group: Int, fresh: Bool, nodes: inout [PlannedNode]) throws(CoreError) {
        let dest = parent.appendingPathComponent(name)
        let folded = FileInfo.fold(name)

        func node(_ d: URL, _ r: Resolution) -> PlannedNode {
            let skipped = r == .skip
            let isFile = info.kind != .directory
            return PlannedNode(source: src, destination: d, kind: info.kind, sourceMark: info.mark, resolution: r,
                               bytes: isFile && !skipped ? info.mark.size : 0,
                               items: isFile && !skipped ? 1 : 0, group: group)
        }
        func descend(_ d: URL, fresh: Bool) throws(CoreError) {
            guard info.kind == .directory else { return }
            var t = fresh ? Set<String>() : Self.foldedNames(in: d)
            let kids = try fs(src.path) { try FileManager().contentsOfDirectory(atPath: src.path) }.sorted()
            for k in kids {
                let u = src.appendingPathComponent(k)
                try place(u, try FileInfo.read(u), into: d, name: k, taken: &t, group: group, fresh: fresh,
                          nodes: &nodes)
            }
        }
        func create(_ n: String, _ r: Resolution) throws(CoreError) {
            taken.insert(FileInfo.fold(n))
            let d = parent.appendingPathComponent(n)
            nodes.append(node(d, r))
            try descend(d, fresh: true)
        }

        if fresh { try create(name, .create); return }
        guard let ex = try? FileInfo.read(dest) else {
            if !taken.contains(folded) { try create(name, .create); return }
            // Clash with a target planned earlier (or a case variant): only keep-both can resolve it.
            guard policy == .keepBoth else { throw .conflictExists(dest.path) }
            let n = Naming.uniqueName(name, folded: taken)
            try create(n, .rename(to: n))
            return
        }

        if ex.kind == .symlink { throw .symlinkAtDestination(dest.path) }
        if policy == .stopOnConflict { throw .conflictExists(dest.path) }
        // A folder is never merged into itself (copy into own parent): it falls through to keep-both.
        let isSelf = FileIdentity.isSelfCopy(source: src, into: parent, as: name, identity: identity)
        if ex.kind == .directory && info.kind == .directory && !isSelf {
            nodes.append(node(dest, .merge))
            try descend(dest, fresh: false)
            return
        }
        let mismatch = (ex.kind == .directory) != (info.kind == .directory)
        switch policy {
        case .skip: nodes.append(node(dest, .skip))
        case .replaceOlder, .replaceAll:
            if mismatch { throw .typeMismatch(dest.path) }
            if policy == .replaceAll || info.mark.modified > ex.mark.modified {
                nodes.append(node(dest, .replace(existing: ex.mark)))
            } else {
                nodes.append(node(dest, .skip))
            }
        case .keepBoth:
            let n = Naming.uniqueName(name, folded: taken)
            try create(n, .rename(to: n))
        case .stopOnConflict: break
        }
    }
}
