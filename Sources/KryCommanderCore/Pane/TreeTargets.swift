import Foundation

extension TreeState {
    /// Entries behind `targets` (the app's copy / trash / compress actions take entries). Marked folders inside a
    /// collapsed branch are still known: their parents were listed when they were expanded.
    public var targetEntries: [Entry] { entries(for: targets) }

    public func entries(for urls: [URL]) -> [Entry] {
        // A path never listed (restored mark) gets a plain directory entry.
        Set(urls.map(\.path)).sorted().map { p in
            entry(p) ?? Entry(url: URL(fileURLWithPath: p, isDirectory: true), name: (p as NSString).lastPathComponent, kind: .directory,
                              size: nil, modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false, mark: .none)
        }
    }

    public mutating func clearMarks() { marks = [] }
}

extension TreeState {
    /// Right-click rule as in `PaneState.contextTargets`: a marked row → all marked folders, otherwise only that row.
    /// The cursor moves to the row; marks never change.
    public mutating func contextTargets(row: Int) -> [Entry] {
        guard rows.indices.contains(row) else { return [] }
        click(row: row)
        return marks.contains(rows[row].url.path) ? targetEntries : entries(for: [rows[row].url])
    }
}
