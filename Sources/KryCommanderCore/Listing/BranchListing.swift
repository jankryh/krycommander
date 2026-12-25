import Foundation

public struct BranchLimits: Sendable, Equatable {
    public var depth: Int, items: Int
    public init(depth: Int = 16, items: Int = 20_000) { self.depth = depth; self.items = items }
}

public enum BranchTruncation: Sendable, Equatable { case depth, items }

public struct BranchResult: Sendable {
    public let entries: [Entry]
    public let truncated: BranchTruncation?
    /// Subfolders that could not be read.
    public let unreadable: Int
}

/// Branch view: every file below a folder in one flat list (ADR-free, plan item 4). Iterative (no recursion, so a deep tree
/// cannot overflow the stack); symlinks are listed and never entered; packages are items, not entered.
public enum BranchListing {
    /// `shouldStop` is polled once per folder; true throws `CancellationError`. A folder deeper than `limits.depth` is not
    /// read (`.depth`); more than `limits.items` files stop the walk (`.items`, exactly `items` entries kept).
    public static func list(root: URL, showHidden: Bool, limits: BranchLimits = BranchLimits(),
                            shouldStop: () -> Bool = { false }) throws -> BranchResult {
        let lister = DirectoryLister()
        var out: [Entry] = [], unreadable = 0, truncated: BranchTruncation?
        var stack: [(url: URL, rel: String, depth: Int)] = [(root, "", 0)]
        walk: while let (dir, rel, depth) = stack.popLast() {
            if shouldStop() { throw CancellationError() }
            let list: [Entry]
            do { list = try lister.list(dir, showHidden: showHidden) }
            catch { if depth == 0 { throw error } else { unreadable += 1; continue } }
            for e in list {
                if e.kind == .directory && !e.isPackage {
                    if depth + 1 > limits.depth { truncated = truncated ?? .depth; continue }
                    stack.append((e.url, rel.isEmpty ? e.name : rel + "/" + e.name, depth + 1))
                    continue
                }
                if out.count >= limits.items { truncated = .items; break walk }
                out.append(Entry(url: e.url, name: e.name, kind: e.kind, size: e.size, modified: e.modified,
                                 isHidden: e.isHidden, isPackage: e.isPackage, mark: e.mark, created: e.created,
                                 permissions: e.permissions, owner: e.owner, relativeDir: rel))
            }
        }
        return BranchResult(entries: out.sorted { $0.id < $1.id }, truncated: truncated, unreadable: unreadable)
    }
}
