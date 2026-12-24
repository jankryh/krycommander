import Foundation

/// How one tab lists its folder. Only the layout differs: cursor, marks and filter live in `PaneState` for every mode
/// (the tree keeps folder-path marks of its own), so a mode switch copies nothing.
public enum ViewMode: String, Sendable, Codable, CaseIterable { case brief, full, tree, thumbnails }

/// Thumbnail edge length in points: 64…256 in steps of 32, default 128 (one global value, `WorkspaceState.thumbnailSize`).
public enum ThumbnailSize {
    public static let range = 64...256, step = 32, `default` = 128
    /// Nearest step inside the range; NaN, infinite → the default.
    public static func clamp(_ v: Double) -> Int {
        guard v.isFinite else { return `default` }
        let s = (min(max(v, Double(range.lowerBound)), Double(range.upperBound)) - Double(range.lowerBound)) / Double(step)
        return range.lowerBound + Int(s.rounded()) * step
    }
    public static func clamp(_ v: Int) -> Int { clamp(Double(v)) }
}

/// Brief mode: names only, flowing top to bottom, then into the next column. Pure math for the renderer.
public struct BriefLayout: Sendable, Equatable {
    public let count: Int, rowsPerColumn: Int, columns: Int, columnWidth: Double

    /// `rowsPerColumn = max(1, ⌊height / rowHeight⌋)`, `columns = ⌈count / rows⌉`; the columns share the pane width but
    /// never get narrower than `minColumnWidth` (the renderer passes the longest visible name plus padding).
    public static func layout(count: Int, paneWidth: Double, paneHeight: Double, rowHeight: Double, minColumnWidth: Double) -> BriefLayout {
        let h = paneHeight.isFinite && rowHeight.isFinite && rowHeight > 0 ? (paneHeight / rowHeight).rounded(.down) : 1
        let rows = max(1, Int(min(max(h, 1), 1e9)))
        let n = max(count, 0), cols = (n + rows - 1) / rows
        let minW = minColumnWidth.isFinite ? max(minColumnWidth, 1) : 1
        let fill = paneWidth.isFinite && cols > 0 ? paneWidth / Double(cols) : minW
        return BriefLayout(count: n, rowsPerColumn: rows, columns: cols, columnWidth: max(minW, fill))
    }

    public func position(of index: Int) -> (column: Int, row: Int)? {
        guard (0..<count).contains(index) else { return nil }
        return (index / rowsPerColumn, index % rowsPerColumn)
    }
    public func index(column: Int, row: Int) -> Int? {
        guard column >= 0, row >= 0, row < rowsPerColumn else { return nil }
        let i = column * rowsPerColumn + row
        return i < count ? i : nil
    }
}

/// Thumbnails mode: a grid of equal cells.
public struct GridLayout: Sendable, Equatable {
    public let width: Double, cell: Double, spacing: Double, count: Int
    public init(width: Double, cell: Double, spacing: Double, count: Int) {
        self.width = width; self.cell = cell; self.spacing = spacing; self.count = max(count, 0)
    }
    public var columns: Int {
        let step = cell + spacing
        guard width.isFinite, step.isFinite, step > 0 else { return 1 }
        return max(1, Int(min((width / step).rounded(.down), 1e9)))
    }
    public var rowHeight: Double { cell + spacing }
    /// Cells in view plus one row of margin on each side, clamped to the item count.
    public func visibleRange(offset: Double, viewportHeight: Double) -> Range<Int> {
        guard count > 0, offset.isFinite, viewportHeight.isFinite, rowHeight > 0 else { return 0..<0 }
        let rows = (count + columns - 1) / columns
        let first = Int(min(max((offset / rowHeight).rounded(.down), 0), Double(rows))) - 1
        let last = Int(min(max(((offset + max(viewportHeight, 0)) / rowHeight).rounded(.up), 0), Double(rows))) + 1
        return min(max(first, 0) * columns, count)..<min(max(last, 0) * columns, count)
    }
}

/// What the thumbnail policy needs to know about one item (the app fills it from resource values).
public struct ThumbnailCandidate: Sendable, Equatable {
    public var isFolder: Bool, isPackage: Bool
    public var isUbiquitous: Bool, isDownloaded: Bool, onNetworkVolume: Bool, cached: Bool
    public init(isFolder: Bool = false, isPackage: Bool = false, isUbiquitous: Bool = false, isDownloaded: Bool = true,
                onNetworkVolume: Bool = false, cached: Bool = false) {
        self.isFolder = isFolder; self.isPackage = isPackage; self.isUbiquitous = isUbiquitous
        self.isDownloaded = isDownloaded; self.onNetworkVolume = onNetworkVolume; self.cached = cached
    }
}

public enum ThumbnailPolicy {
    /// Folders and packages get their icon; an evicted iCloud file must not be downloaded for a thumbnail;
    /// a network volume is only asked when the system already has the thumbnail cached.
    public static func shouldRequest(_ c: ThumbnailCandidate) -> Bool {
        if c.isFolder || c.isPackage { return false }
        if c.cached { return true }
        if c.isUbiquitous && !c.isDownloaded { return false }
        return !c.onNetworkVolume
    }
}

/// Which cells have a thumbnail request in flight. `update` returns what to start and what to cancel for the new
/// visible range; `finish` forgets a delivered one. Cells that scroll away are cancelled, never left running.
public struct ThumbnailRequests: Sendable, Equatable {
    public private(set) var inFlight: Set<Int> = []
    public init() {}
    public mutating func update(visible: Range<Int>, eligible: (Int) -> Bool, have: (Int) -> Bool = { _ in false }) -> (start: [Int], cancel: [Int]) {
        let cancel = inFlight.filter { !visible.contains($0) }.sorted()
        inFlight.subtract(cancel)
        let start = visible.filter { !inFlight.contains($0) && !have($0) && eligible($0) }
        inFlight.formUnion(start)
        return (start, cancel)
    }
    public mutating func finish(_ i: Int) { inFlight.remove(i) }
    public mutating func cancelAll() -> [Int] { defer { inFlight = [] }; return inFlight.sorted() }
}
