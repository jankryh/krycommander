import Foundation

/// Device + inode: the only reliable "same file" test (paths differ by case on APFS, by symlinked parents, ...).
struct FileID: Hashable, Sendable { let dev: Int64; let ino: UInt64 }

public enum FileIdentity {
    /// App probe: would copying `source` into `folder` under its own name land on itself?
    public static func isSelfCopy(source: URL, into folder: URL) -> Bool {
        isSelfCopy(source: source, into: folder, as: nil, identity: read)
    }

    /// lstat: a symlink is its own identity, never followed. nil when the path does not exist.
    static func read(_ url: URL) -> FileID? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return FileID(dev: Int64(st.st_dev), ino: UInt64(st.st_ino))
    }

    /// True when copying `source` into `folder` as `name` would land on the source itself.
    /// Single source of truth for Planner, ConflictResolver and the app probe.
    /// Unknown identity (nil) = not self (the planner cannot replace a missing dest anyway); a volume with st_ino == 0
    /// makes everything look self -> keep-both, the safe direction.
    /// `identity` is injectable so tests can simulate case-folding.
    static func isSelfCopy(source: URL, into folder: URL, as name: String?,
                           identity: (URL) -> FileID?) -> Bool {
        let name = name ?? source.lastPathComponent
        let parent = source.deletingLastPathComponent().resolvingSymlinksInPath()
        let folder = folder.resolvingSymlinksInPath()
        // Fast path: same strings.
        if parent.standardizedFileURL.path == folder.standardizedFileURL.path, name == source.lastPathComponent { return true }
        // Identity: same parent folder AND the target entry is the source entry.
        guard let p = identity(parent), p == identity(folder),
              let s = identity(source), s == identity(folder.appendingPathComponent(name)) else { return false }
        return true
    }
}
