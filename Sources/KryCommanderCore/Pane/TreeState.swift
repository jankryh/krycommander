import Foundation

public struct TreeRow: Sendable, Equatable {
    public let url: URL, name: String, depth: Int, expanded: Bool
}

/// Tree mode: folders only, rooted at the tab folder. Session state; marks are folder paths. Everything is iterative
/// (a path of thousands of levels must not use stack). `children` lists the sub-folders of a folder, nil = unreadable.
public struct TreeState: Sendable {
    public typealias Children = @Sendable (URL) -> [Entry]?
    public private(set) var root: URL
    public var showHidden = false { didSet { cache = [:]; stale = []; rebuild() } }
    public var filter = "" { didSet { rebuild() } }
    public private(set) var rows: [TreeRow] = []
    public private(set) var cursorPath: String?
    public internal(set) var marks: Set<String> = []
    private var expanded: Set<String> = []
    private var cache: [String: [Entry]] = [:]
    /// Every folder entry ever listed; survives `refresh()` so marks in a collapsed branch keep their entry.
    private var known: [String: Entry] = [:]
    /// Folders the last rebuild needed but has no (fresh) listing for; only filled without a `children` provider.
    public private(set) var missing: [URL] = []
    private var stale: Set<String> = []
    private let children: Children?
    /// The tab folder itself as an always-open first row (depth 0); everything else sits one level deeper.
    public let showRoot: Bool

    /// Without `children` the owner lists folders itself (off the main thread): it reads `missing` and calls `supply`.
    public init(root: URL, showHidden: Bool = false, showRoot: Bool = false, children: Children? = nil) {
        self.root = root; self.children = children; self.showRoot = showRoot; self.showHidden = showHidden
        rebuild(); cursorPath = rows.first?.url.path
    }

    /// Row index of every row path, rebuilt with the rows: cursor lookups are O(1).
    private var rowIndex: [String: Int] = [:]
    public var cursor: Int? { cursorPath.flatMap { rowIndex[$0] } }
    public var cursorRow: TreeRow? { cursor.map { rows[$0] } }

    /// Lazy: a folder is listed the first time it is expanded (or needed for a filter); an unreadable one is empty.
    private mutating func kids(_ u: URL) -> [Entry] {
        if let c = cache[u.path], !stale.contains(u.path) { return c }
        guard let children else {
            if !missing.contains(u) { missing.append(u) }
            return cache[u.path] ?? []
        }
        return store(u, children(u))
    }

    private mutating func store(_ u: URL, _ list: [Entry]?) -> [Entry] {
        let k = sorted((list ?? []).filter { $0.kind == .directory && (showHidden || !$0.isHidden) }, by: SortSpec(key: .name))
        cache[u.path] = k; stale.remove(u.path)
        for e in k { known[e.url.path] = e }
        return k
    }

    /// Delivers the listing of a folder (nil = unreadable). Ignored unless the last rebuild asked for that folder, so a
    /// late answer for a collapsed or re-rooted folder does nothing.
    public mutating func supply(_ url: URL, _ list: [Entry]?) {
        guard missing.contains(url) else { return }
        _ = store(url, list); rebuild()
    }

    func entry(_ path: String) -> Entry? { known[path] }

    /// Forgets the listed children (the folder changed on disk); expansion, marks and cursor stay.
    public mutating func refresh() {
        if children == nil { stale = Set(cache.keys) } else { cache = [:] }   // owner-listed: old rows stay until the new listing arrives
        rebuild()
    }

    private mutating func rebuild() {
        missing = []
        var out: [TreeRow] = []
        let base = showRoot ? 1 : 0
        if showRoot { out.append(TreeRow(url: root, name: root.lastPathComponent.isEmpty ? "/" : root.lastPathComponent, depth: 0, expanded: true)) }
        var stack: [(Entry, Int)] = kids(root).reversed().map { ($0, base) }
        while let (e, d) = stack.popLast() {
            let open = expanded.contains(e.url.path)
            out.append(TreeRow(url: e.url, name: e.name, depth: d, expanded: open))
            if open { stack.append(contentsOf: kids(e.url).reversed().map { ($0, d + 1) }) }
        }
        let q = FilterQuery(filter)
        if !q.isEmpty {
            // A matching row keeps its ancestors (the open chain of shallower rows before it).
            var keep = Array(repeating: false, count: out.count), chain: [Int] = []
            if showRoot, !out.isEmpty { keep[0] = true }
            for i in out.indices {
                while let l = chain.last, out[l].depth >= out[i].depth { chain.removeLast() }
                if q.matches(out[i].name) { keep[i] = true; for a in chain { keep[a] = true } }
                chain.append(i)
            }
            out = out.indices.filter { keep[$0] }.map { out[$0] }
        }
        rows = out
        rowIndex = Dictionary(out.enumerated().map { ($1.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        if cursor == nil {
            // a collapsed or filtered-out cursor row moves to its nearest visible ancestor
            var a = cursorPath.map { ($0 as NSString).deletingLastPathComponent }
            while let p = a, p.count > 1, rowIndex[p] == nil { a = (p as NSString).deletingLastPathComponent }
            cursorPath = a.flatMap { rowIndex[$0] != nil ? $0 : nil } ?? rows.first?.url.path
        }
    }

    public mutating func move(_ m: CursorMove) {
        guard !rows.isEmpty else { cursorPath = nil; return }
        let c = cursor ?? 0, last = rows.count - 1
        let i: Int
        switch m {
        case .up: i = c - 1
        case .down: i = c + 1
        case .pageUp(let n): i = c - n
        case .pageDown(let n): i = c + n
        case .home: i = 0
        case .end: i = last
        }
        cursorPath = rows[min(max(i, 0), last)].url.path
    }

    /// →: a collapsed folder expands; an expanded one moves to its first child.
    public mutating func right() {
        guard let c = cursor else { return }
        if !rows[c].expanded { expanded.insert(rows[c].url.path); rebuild() }
        else if c + 1 < rows.count, rows[c + 1].depth > rows[c].depth { cursorPath = rows[c + 1].url.path }
    }

    /// ←: an expanded folder collapses; otherwise the cursor moves to the parent (nothing at the top level).
    public mutating func left() {
        guard let c = cursor else { return }
        if showRoot, c == 0 { return }   // the root stays open
        if rows[c].expanded { expanded.remove(rows[c].url.path); rebuild(); return }
        if let p = rows[..<c].lastIndex(where: { $0.depth < rows[c].depth }) { cursorPath = rows[p].url.path }
    }

    /// Return: the folder to navigate the tab into; the caller then calls `reroot`.
    public var enterTarget: URL? { cursorRow?.url }

    /// Footer count: folders on screen, not the root row and not hidden ones that are filtered out.
    public var visibleCount: Int { rows.count - (showRoot && !rows.isEmpty ? 1 : 0) }

    public mutating func reroot(_ url: URL) {
        root = url; expanded = []; cache = [:]; known = [:]; stale = []; marks = []; filter = ""; cursorPath = nil
        rebuild(); cursorPath = rows.first?.url.path
    }

    public mutating func click(row: Int) { if rows.indices.contains(row) { cursorPath = rows[row].url.path } }

    /// Space / Cmd+click: toggles the mark on a folder path, on any level.
    public mutating func toggleMark(row: Int? = nil) {
        guard let r = row ?? cursor, rows.indices.contains(r) else { return }
        cursorPath = rows[r].url.path
        if marks.remove(rows[r].url.path) == nil { marks.insert(rows[r].url.path) }
    }

    /// Marked folders (sorted by path), else the cursor folder.
    public var targets: [URL] {
        if !marks.isEmpty { return marks.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) } }
        return cursorRow.map { [$0.url] } ?? []
    }
}
