import Foundation

public struct DuplicateSpec: Sendable, Equatable {
    /// Name filter like the name search: substring or glob, `;`-separated list. Empty = every file.
    public var nameFilter = ""
    public var recursive = true, includeHidden = false
    public var minSize: Int64 = 1
    /// The group key also holds the folded name (`Foto.JPG` = `foto.jpg`).
    public var sameName = false
    public var walkLimit = 100_000
    public init() {}
}

public struct DuplicateProgress: Sendable, Equatable {
    public var filesWalked = 0, bytesHashed: Int64 = 0, bytesTotal: Int64 = 0
    public init(filesWalked: Int = 0, bytesHashed: Int64 = 0, bytesTotal: Int64 = 0) {
        self.filesWalked = filesWalked; self.bytesHashed = bytesHashed; self.bytesTotal = bytesTotal
    }
}

public struct DuplicateFile: Sendable, Equatable, Hashable {
    public let url: URL, mark: FileMark
    public var modified: Date { mark.modified }
    public var size: Int64 { mark.size }
}

/// Identical files (same size and SHA-256), sorted by path.
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    public var id: String { digest }
    public let digest: String
    public let files: [DuplicateFile]
    public var size: Int64 { files.first?.size ?? 0 }
    /// What removing every copy but one frees.
    public var reclaimable: Int64 { size * Int64(max(0, files.count - 1)) }
    /// Shown in the refusal message.
    public var label: String { files.first?.url.lastPathComponent ?? digest }
}

public enum DuplicateKeep: Sendable { case newest, oldest }

public struct DuplicateScanResult: Sendable, Equatable {
    public var groups: DuplicateGroups
    /// iCloud placeholders (never read) and files that could not be read.
    public var skipped = 0
    /// The walk stopped at `walkLimit`.
    public var truncated = false
}

public struct DuplicateGroups: Sendable, Equatable {
    public let groups: [DuplicateGroup]
    public init(_ groups: [DuplicateGroup]) { self.groups = groups }

    public var reclaimable: Int64 { groups.reduce(0) { $0 + $1.reclaimable } }

    /// Bytes freed by moving exactly these files to the Trash.
    public func reclaimable(marked: Set<URL>) -> Int64 {
        groups.reduce(0) { $0 + $1.size * Int64($1.files.filter { marked.contains($0.url) }.count) }
    }

    /// Keeps exactly one file per group (by modification date, ties: first in path order) and marks the rest.
    public func markAllBut(_ keep: DuplicateKeep) throws(CoreError) -> Set<URL> {
        try mark { g in
            g.files.sorted { a, b in a.modified != b.modified ? (keep == .newest ? a.modified > b.modified : a.modified < b.modified) : a.url.path < b.url.path }.first
        }
    }

    /// Marks every file of a group except the one `keeping` returns. Refuses (here as in `trashPlan`) when that would empty a group.
    func mark(keeping: (DuplicateGroup) -> DuplicateFile?) throws(CoreError) -> Set<URL> {
        var out = Set<URL>()
        for g in groups { out.formUnion(g.files.filter { $0 != keeping(g) }.map(\.url)) }
        try validate(marked: out)
        return out
    }

    /// Q14: a group must keep at least one file.
    public func validate(marked: Set<URL>) throws(CoreError) {
        for g in groups where !g.files.isEmpty && g.files.allSatisfy({ marked.contains($0.url) }) { throw .wouldDeleteAllCopies(g.label) }
    }

    /// A normal Trash plan for the marked files. The nodes carry the scan's marks, so a file changed since the scan fails as an item.
    /// `exists` (lstat by default) re-checks the kept members right now: a group whose kept files all vanished since the scan is refused.
    public func trashPlan(marked: Set<URL>, planner: Planner, exists: (URL) -> Bool = { var st = stat(); return lstat($0.path, &st) == 0 }) throws(CoreError) -> OperationPlan {
        try validate(marked: marked)
        for g in groups where g.files.contains(where: { marked.contains($0.url) }) && !g.files.contains(where: { !marked.contains($0.url) && exists($0.url) }) {
            throw .wouldDeleteAllCopies(g.label)
        }
        let known = Dictionary(groups.flatMap { $0.files }.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        if let stranger = marked.first(where: { known[$0] == nil }) { throw .notFound(stranger.path) }
        let files = marked.compactMap { known[$0] }.sorted { $0.url.path < $1.url.path }
        let base = try planner.trash(files.map(\.url))
        let nodes = zip(base.topLevel, files).map { n, f in
            PlannedNode(source: n.source, destination: n.destination, kind: .file, sourceMark: f.mark, resolution: n.resolution,
                        bytes: f.size, items: 1, group: n.group)
        }
        return OperationPlan(kind: .trash, policy: .stopOnConflict, destinationFolder: nil, topLevel: nodes, nodes: nodes, strategy: nil)
    }
}

/// Finds identical files: size, then a hash of the first 64 KiB, then the full SHA-256 (V15-AC-27, 28). Never opens a placeholder,
/// a unique size, or a symlink; hard links of one inode count once.
public enum DuplicateFinder {
    public static let prefixBytes = 64 * 1024

    public static func scan(root: URL, spec: DuplicateSpec, provider: any DigestProvider, reader: any ChunkReader = FileChunkReader(),
                            isPlaceholder: @Sendable (URL) -> Bool, shouldStop: () -> Bool = { Task.isCancelled },
                            progress: (DuplicateProgress) -> Void = { _ in }) throws -> DuplicateScanResult {
        var prog = DuplicateProgress(), skipped = 0, truncated = false
        let filters = spec.nameFilter.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { FilterQuery($0) }
        let fm = FileManager()

        // 1. walk: regular files only, hard links collapsed, bucketed by size (and folded name)
        var buckets: [String: [DuplicateFile]] = [:], seen = Set<FileID>()
        var stack = [root]
        walk: while let dir = stack.popLast() {
            if shouldStop() { throw CancellationError() }
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            var subdirs: [URL] = []
            for n in names.sorted() {
                if shouldStop() { throw CancellationError() }
                let legacy = CloudPlaceholder.isLegacyName(n)
                if !spec.includeHidden, n.hasPrefix("."), !legacy { continue }
                let u = dir.appendingPathComponent(n)
                guard let info = try? FileInfo.read(u) else { continue }
                if info.kind == .directory { if spec.recursive { subdirs.append(u) }; continue }
                guard info.kind == .file, isRegular(u) else { continue }                       // symlinks, FIFOs, sockets: never
                let real = legacy ? String(n.dropFirst().dropLast(7)) : n
                if !filters.isEmpty, !filters.contains(where: { $0.matches(real) }) { continue }
                prog.filesWalked += 1
                if prog.filesWalked > spec.walkLimit { prog.filesWalked -= 1; truncated = true; break walk }
                if prog.filesWalked % 256 == 0 { progress(prog) }
                if legacy || isPlaceholder(u) { skipped += 1; continue }
                guard info.mark.size >= spec.minSize else { continue }
                guard seen.insert(FileID(dev: Int64(bitPattern: info.mark.device), ino: info.mark.inode)).inserted else { continue }   // a hard link of a file already seen
                buckets["\(info.mark.size)" + (spec.sameName ? "\u{0}" + FileInfo.fold(n) : ""), default: []].append(DuplicateFile(url: u, mark: info.mark))
            }
            stack.append(contentsOf: subdirs.reversed())
        }
        let candidates = buckets.values.filter { $0.count > 1 }
        prog.bytesTotal = candidates.reduce(0) { $0 + $1.reduce(0) { $0 + $1.size } }
        progress(prog)

        // 2. prefix hash (only for files bigger than the prefix), then 3. full hash of what still matches
        var groups: [DuplicateGroup] = []
        for bucket in candidates.sorted(by: { $0[0].url.path < $1[0].url.path }) {
            var byPrefix: [String: [DuplicateFile]] = [:]
            for f in bucket {
                if shouldStop() { throw CancellationError() }
                guard f.size > Int64(prefixBytes) else { byPrefix["", default: []].append(f); continue }
                do {
                    var h = try provider.hasher(.sha256)
                    let head = try reader.read(f.url, offset: 0, length: prefixBytes)
                    head.withUnsafeBytes { h.update($0) }
                    prog.bytesHashed += Int64(head.count)
                    byPrefix[hex(h.finalize()), default: []].append(f)
                } catch is CancellationError { throw CancellationError() }
                catch { skipped += 1 }
            }
            for same in byPrefix.values where same.count > 1 {
                var byFull: [String: [DuplicateFile]] = [:]
                for f in same {
                    do {
                        let before = prog.bytesHashed
                        let d = try Checksum.compute(f.url, provider: provider, reader: reader, isPlaceholder: isPlaceholder, shouldStop: shouldStop,
                                                     progress: { prog.bytesHashed += $0 })
                        guard case .hex(let digest) = d else { skipped += 1; prog.bytesHashed = before; continue }
                        byFull[digest, default: []].append(f)
                        progress(prog)
                    } catch is CancellationError { throw CancellationError() }
                    catch { skipped += 1 }
                }
                for (digest, files) in byFull where files.count > 1 {
                    groups.append(DuplicateGroup(digest: digest + (spec.sameName ? ":" + FileInfo.fold(files[0].url.lastPathComponent) : ""),
                                                 files: files.sorted { $0.url.path < $1.url.path }))
                }
            }
        }
        progress(prog)
        groups.sort { ($0.size, $0.files[0].url.path) > ($1.size, $1.files[0].url.path) }       // biggest files first, stable
        return DuplicateScanResult(groups: DuplicateGroups(groups), skipped: skipped, truncated: truncated)
    }

    private static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    private static func isRegular(_ u: URL) -> Bool {
        var st = stat()
        return lstat(u.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }
}
