import Foundation

public enum CursorMove: Sendable { case up, down, pageUp(Int), pageDown(Int), home, end }

/// One pane: entries + filter + sort + cursor + selection. Pure value, no I/O.
public struct PaneState: Sendable {
    public private(set) var folder: URL
    public private(set) var visible: [Entry] = []          // filtered + sorted
    public var filter: String = "" { didSet { refilter() } }
    public var sort: SortSpec { didSet { refilter() } }
    /// Computed folder sizes by name (M2-AC-23); used by size sorting only.
    public var folderSizes: [String: Int64] = [:] { didSet { refilter() } }
    public private(set) var selection: Set<String> = []     // names
    private var all: [Entry] = []
    private var cursorName: String?
    private var anchor: String?

    public init(folder: URL, sort: SortSpec = SortSpec(key: .name)) {
        self.folder = folder; self.sort = sort
    }

    public var cursor: Int? { cursorName.flatMap { n in visible.firstIndex { $0.name == n } } }

    /// Name of the synthetic first row that goes one level up (Total Commander style).
    public static let parentRowName = ".."
    /// True when the cursor is on the `..` row.
    public var isOnParentRow: Bool { cursorName == Self.parentRowName && cursor != nil }
    /// The real entry under the cursor (`nil` on the `..` row or in an empty list).
    public var cursorEntry: Entry? { isOnParentRow ? nil : cursor.map { visible[$0] } }

    /// Selected entries if any, otherwise the cursor entry.
    public var targets: [Entry] {
        let marked = all.filter { selection.contains($0.name) }
        if !marked.isEmpty { return sorted(marked, by: sort) }
        return cursorEntry.map { [$0] } ?? []
    }

    public mutating func load(_ entries: [Entry]) {
        all = entries
        selection.formIntersection(Set(entries.map(\.name)))
        refilter()
    }

    private mutating func refilter() {
        let q = FilterQuery(filter)
        visible = sorted(all.filter { q.matches($0.name) }, by: sort, folderSizes: folderSizes)
        // `..` is always first, but hidden while filtering so the list shows only matches.
        if filter.isEmpty, let up = parent() {
            visible.insert(Entry(url: up.folder, name: Self.parentRowName, kind: .directory, size: nil,
                                 modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false,
                                 mark: .none), at: 0)
        }
        if cursor == nil { cursorName = visible.first?.name }
        if let a = anchor, !visible.contains(where: { $0.name == a }) { anchor = nil }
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
        cursorName = visible[min(max(i, 0), last)].name
    }

    /// Space: toggle the mark on the cursor item, optionally moving down.
    public mutating func toggleMark(advance: Bool) {
        guard let c = cursor else { return }
        let n = visible[c].name
        if n != Self.parentRowName {
            if selection.remove(n) == nil { selection.insert(n) }
            anchor = n
        }
        if advance { move(.down) }
    }

    /// Shift+move: marks the range anchor → new cursor.
    public mutating func extend(_ m: CursorMove) {
        guard let c = cursor else { return }
        if anchor == nil, visible[c].name != Self.parentRowName { anchor = visible[c].name }
        move(m)
        guard let a = visible.firstIndex(where: { $0.name == anchor }), let n = cursor else { return }
        for e in visible[min(a, n)...max(a, n)] where e.name != Self.parentRowName { selection.insert(e.name) }
    }

    public mutating func selectAll() { selection = Set(visible.map(\.name)).subtracting([Self.parentRowName]) }
    public mutating func deselectAll() { selection = []; anchor = nil }

    /// Entering a folder resets filter, selection and entries (caller then `load`s).
    public mutating func enter(_ folder: URL) {
        self.folder = folder
        all = []; visible = []; cursorName = nil; anchor = nil; selection = []; filter = ""; folderSizes = [:]
    }

    public func parent() -> (folder: URL, focus: String)? {
        let p = folder.standardizedFileURL
        guard p.path != "/" else { return nil }
        return (p.deletingLastPathComponent(), p.lastPathComponent)
    }

    /// Put the cursor on a named entry if visible (after going to the parent, or a mouse click).
    public mutating func focus(_ name: String) {
        if visible.contains(where: { $0.name == name }) { cursorName = name }
    }
}
