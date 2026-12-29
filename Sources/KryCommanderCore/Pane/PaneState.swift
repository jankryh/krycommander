import Foundation

public enum CursorMove: Sendable { case up, down, pageUp(Int), pageDown(Int), home, end }

/// One pane: entries + filter + sort + cursor + selection. Pure value, no I/O.
public struct PaneState: Sendable {
    public private(set) var folder: URL
    public private(set) var visible: [Entry] = [] { didSet { revision &+= 1 } }         // filtered + sorted
    /// Changes whenever the rows or the marks change, never on a cursor move: the canvases rebuild their items only then (V16-AC-23).
    public private(set) var revision = 0
    public var filter: String = "" { didSet { refilter() } }
    public var sort: SortSpec { didSet { if sort != oldValue && !adopting { resort() } } }
    /// Computed folder sizes by name (M2-AC-23); used by size sorting only.
    public var folderSizes: [String: Int64] = [:]       // never re-sorts here: `ListingSync.sizesChanged` asks for an off-main sort (V17-AC-16)
    /// Bumped whenever `all` is replaced (`enter`, `load`); a sort only reorders (V17-AC-14).
    public private(set) var rowsEpoch = 0
    /// Finder kind text of an entry, injected by the app; read only when sorting by Kind (1.4).
    public var kindName: @Sendable (Entry) -> String = { _ in "" } { didSet { if sort.key == .kind { resort() } } }
    public private(set) var selection: Set<String> = [] { didSet { revision &+= 1 } }     // names
    /// Sorted once (by `prepare`); filtering keeps this order. `allFolded` is parallel: the folded names the filter reads.
    var all: [Entry] = []
    var allFolded: [String] = []
    /// Row of every visible id: the cursor and `focus` are O(1) (V16-AC-21).
    private var visibleIndex: [String: Int] = [:]
    /// Operation counters for the complexity tests (V16-AC-18, 20); never read by the app.
    struct Stats: Sendable, Equatable { var sorts = 0, folds = 0 }
    var stats = Stats()
    private var cursorName: String?
    private var adopting = false
    private var anchor: String?

    public init(folder: URL, sort: SortSpec = SortSpec(key: .name)) {
        self.folder = folder; self.sort = sort
    }

    public var cursor: Int? { cursorName.flatMap { visibleIndex[$0] } }

    /// Name of the synthetic first row that goes one level up (Total Commander style).
    public static let parentRowName = ".."
    /// True when the cursor is on the `..` row.
    public var isOnParentRow: Bool { cursorName == Self.parentRowName && cursor != nil }
    /// The real entry under the cursor (`nil` on the `..` row or in an empty list).
    public var cursorEntry: Entry? { isOnParentRow ? nil : cursor.map { visible[$0] } }

    /// Selected entries if any, otherwise the cursor entry.
    public var targets: [Entry] {
        let marked = all.filter { selection.contains($0.id) }
        if !marked.isEmpty { return sorted(marked, by: sort) }
        return cursorEntry.map { [$0] } ?? []
    }

    /// Convenience for tests and small lists: prepares on the calling thread. The app prepares off the main thread.
    public mutating func load(_ entries: [Entry]) {
        load(Self.prepare(entries, sort: sort, folderSizes: folderSizes, kind: kindName))
    }

    /// True when `load(p)` would not have to sort (same key, and the same folder sizes for a size sort).
    public func isCurrent(_ p: PreparedListing) -> Bool { p.sort == sort && (sort.key != .size || p.folderSizes == folderSizes) }

    /// O(n), no sort and no fold when `p` was prepared for the current sort (otherwise the sort changed while it was being built: re-sort once).
    public mutating func load(_ p: PreparedListing) {
        rowsEpoch &+= 1
        if isCurrent(p) {
            all = p.entries; allFolded = p.folded
        } else {
            let q = Self.prepare(p.entries, sort: sort, folderSizes: folderSizes, kind: kindName)
            stats.sorts += 1; stats.folds += q.folded.count
            all = q.entries; allFolded = q.folded
        }
        selection.formIntersection(Set(all.map(\.id)))
        refilter()
    }

    /// The rows before filtering (what a sort-key change re-prepares off the main thread).
    public var unfilteredEntries: [Entry] { all }

    /// A sort change prepared off the main thread: takes its key and loads it without sorting here.
    /// A listing that no longer matches (folder sizes changed meanwhile) is re-sorted once by `load`, so a stale one stays correct.
    public mutating func adopt(_ p: PreparedListing) {
        adopting = true; sort = p.sort; adopting = false
        load(p)
    }

    private mutating func resort() {
        let q = Self.prepare(all, sort: sort, folderSizes: folderSizes, kind: kindName)
        stats.sorts += 1; stats.folds += q.folded.count
        all = q.entries; allFolded = q.folded
        refilter()
    }

    /// Filters the already sorted `all` by the pre-folded names: order preserved, no sort, no fold (V16-AC-20).
    private mutating func refilter() {
        let q = FilterQuery(filter)
        if q.isEmpty { visible = all } else {
            var out: [Entry] = []
            for i in all.indices where q.matches(folded: allFolded[i]) { out.append(all[i]) }
            visible = out
        }
        // `..` is always first, but hidden while filtering so the list shows only matches.
        if filter.isEmpty, let up = parent() {
            visible.insert(Entry(url: up.folder, name: Self.parentRowName, kind: .directory, size: nil,
                                 modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false,
                                 mark: .none), at: 0)
        }
        visibleIndex = Dictionary(minimumCapacity: visible.count)
        for (i, e) in visible.enumerated() { visibleIndex[e.id] = i }
        if cursor == nil { cursorName = visible.first?.id }
        if let a = anchor, visibleIndex[a] == nil { anchor = nil }
    }

    public mutating func move(_ m: CursorMove) {
        guard !visible.isEmpty else { cursorName = nil; return }
        let c = cursor ?? 0, last = visible.count - 1
        let i: Int
        switch m {
        case .up: i = c - 1
        case .down: i = c + 1
        case .pageUp(let n): i = c - n
        case .pageDown(let n): i = c + n
        case .home: i = 0
        case .end: i = last
        }
        cursorName = visible[min(max(i, 0), last)].id
    }

    /// Space: toggle the mark on the cursor item, optionally moving down.
    public mutating func toggleMark(advance: Bool) {
        guard let c = cursor else { return }
        let n = visible[c].id
        if n != Self.parentRowName {
            if selection.remove(n) == nil { selection.insert(n) }
            anchor = n
        }
        if advance { move(.down) }
    }

    /// Shift+move: marks the range anchor → new cursor.
    public mutating func extend(_ m: CursorMove) {
        guard let c = cursor else { return }
        if anchor == nil, visible[c].id != Self.parentRowName { anchor = visible[c].id }
        move(m)
        guard let a = anchor.flatMap({ visibleIndex[$0] }), let n = cursor else { return }
        for e in visible[min(a, n)...max(a, n)] where e.id != Self.parentRowName { selection.insert(e.id) }
    }

    // MARK: mouse (Total Commander rules) — rows are indices into `visible`

    private func name(atRow r: Int) -> String? { visible.indices.contains(r) ? visible[r].id : nil }

    /// Plain click: cursor only, marks untouched; the clicked row becomes the range anchor.
    public mutating func click(row: Int) {
        guard let n = name(atRow: row) else { return }
        cursorName = n
        if n != Self.parentRowName { anchor = n }
    }

    /// Cmd+click: toggles the row's mark (never `..`), moves the cursor, sets the anchor.
    public mutating func toggleMark(row: Int) {
        guard let n = name(atRow: row) else { return }
        cursorName = n
        guard n != Self.parentRowName else { return }
        if selection.remove(n) == nil { selection.insert(n) }
        anchor = n
    }

    /// Shift+click: marks anchor…row (the cursor when there is no anchor); the anchor stays as the pivot.
    public mutating func markRange(toRow row: Int) {
        guard let n = name(atRow: row) else { return }
        let from = anchor.flatMap { visibleIndex[$0] } ?? cursor ?? row
        for e in visible[min(from, row)...max(from, row)] where e.id != Self.parentRowName { selection.insert(e.id) }
        cursorName = n
    }

    /// Right-click target rule (same as drag): a marked row → all marked entries, otherwise only that row.
    /// The cursor moves to the row; marks never change. `..` or an invalid row → `[]`.
    public mutating func contextTargets(row: Int) -> [Entry] {
        guard let n = name(atRow: row), n != Self.parentRowName else { return [] }
        cursorName = n
        return selection.contains(n) ? targets : [visible[row]]
    }

    // MARK: select by pattern (+ − *)

    private func isFile(_ e: Entry) -> Bool {
        e.id != Self.parentRowName && (e.kind == .file || (e.kind == .symlink && DirectoryLister.folderTarget(of: e) == nil))
    }

    /// Select marks matching files only; deselect unmarks matching files and folders. Visible rows only.
    /// An empty or invalid pattern changes nothing.
    public mutating func markMatching(_ pattern: String, select: Bool) {
        guard let m = Glob.anyOf(pattern) else { return }
        for e in visible where e.id != Self.parentRowName && m(e.name) {
            if select { if isFile(e) { selection.insert(e.id) } } else { selection.remove(e.id) }
        }
    }

    /// Inverts the marks of the visible files; folders and `..` are untouched.
    public mutating func invertMarks() {
        for e in visible where isFile(e) { if selection.remove(e.id) == nil { selection.insert(e.id) } }
    }

    /// Pre-filled pattern: `*.ext` of the file under the cursor, otherwise `*.*`.
    public var defaultSelectPattern: String {
        guard let e = cursorEntry, e.kind != .directory else { return "*.*" }
        let ext = (e.name as NSString).pathExtension
        return ext.isEmpty ? "*.*" : "*." + ext
    }

    public mutating func selectAll() { selection = Set(visible.map(\.id)).subtracting([Self.parentRowName]) }
    public mutating func deselectAll() { selection = []; anchor = nil }

    /// Entering a folder resets filter, selection and entries (caller then `load`s).
    public mutating func enter(_ folder: URL) {
        self.folder = folder; rowsEpoch &+= 1
        all = []; allFolded = []; visible = []; visibleIndex = [:]; cursorName = nil; anchor = nil; selection = []; filter = ""; folderSizes = [:]
    }

    public func parent() -> (folder: URL, focus: String)? {
        let p = folder.standardizedFileURL
        guard p.path != "/" else { return nil }
        return (p.deletingLastPathComponent(), p.lastPathComponent)
    }

    /// Put the cursor on a named entry if visible (after going to the parent, or a mouse click).
    public mutating func focus(_ name: String) {
        if visibleIndex[name] != nil { cursorName = name }
    }
}
