import Foundation

public struct CompareOptions: Sendable, Equatable {
    public var recursive = true, byContent = false, ignoreDate = false, includeHidden = false
    /// Seconds two modification dates may differ and still count as equal (FAT/exFAT keep 2 s resolution).
    public var tolerance: TimeInterval = 2
    /// `;`-separated glob list (`Glob.anyOf`) limiting the compared FILES; folders are always traversed. Empty = all.
    public var filter = ""
    public init() {}
}

public enum CompareStatus: String, Sendable, Equatable { case equal, different, leftOnly, rightOnly, typeConflict }

/// One side of a row. Folders carry subtree totals (`size` = bytes, `items` = files).
public struct CompareSide: Sendable, Equatable {
    public let url: URL, kind: EntryKind, size: Int64, modified: Date, items: Int
    let linkTarget: String?
}

public struct CompareRow: Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public let relativePath: String
    public let left: CompareSide?, right: CompareSide?
    public let status: CompareStatus
}

/// Reads file chunks for the content compare; tests count the calls.
public protocol ChunkReader: Sendable {
    func read(_ url: URL, offset: Int64, length: Int) throws -> Data
}

public struct FileChunkReader: ChunkReader {
    public init() {}
    public func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        try h.seek(toOffset: UInt64(offset))
        return try h.read(upToCount: length) ?? Data()
    }
}

public enum FolderCompare {
    public static let chunkSize = 64 * 1024

    /// Walks both folders (iteratively: depth cannot overflow the stack) and classifies every name.
    /// Throws `CancellationError` when the task is cancelled; no partial result is returned then.
    /// Symlinks are compared by their target text and never followed; a symlink that differs from its counterpart is a
    /// `typeConflict` (never overwritten). Names are matched exactly; a left-only and a right-only name that differ only by
    /// case or Unicode normalization (`A.txt` / `a.txt`, NFD / NFC) are one skip-only `typeConflict` row, never two one-sided rows.
    public static func compare(left: URL, right: URL, options: CompareOptions,
                               isPlaceholder: @Sendable (URL) -> Bool, reader: any ChunkReader = FileChunkReader()) async throws -> CompareResult {
        for root in [left, right] where (try? FileInfo.read(root))?.kind != .directory { throw CoreError.typeMismatch(root.path) }
        if let a = FileIdentity.read(left), a == FileIdentity.read(right) { throw CoreError.noOp }   // the same folder twice
        let match: (@Sendable (String) -> Bool)? = options.filter.isEmpty ? nil : Glob.anyOf(options.filter)
        if !options.filter.isEmpty, match == nil { throw CoreError.invalidContent(options.filter) }
        var rows: [CompareRow] = []
        var stack: [String] = [""]                       // relative folder paths still to visit
        while let rel = stack.popLast() {
            try Task.checkCancellation()
            let l = left.appendingPathComponent(rel), r = right.appendingPathComponent(rel)
            let ln = names(l, hidden: options.includeHidden), rn = names(r, hidden: options.includeHidden)
            // Names are compared byte-exact (Swift String == would merge NFC/NFD names that are different files on Linux).
            func raw(_ n: String) -> [UInt8] { Array(n.utf8) }
            let lset = Set(ln.map(raw)), rset = Set(rn.map(raw))
            // Folded-name twins (left-only vs right-only) become one skip-only row: on a case-insensitive volume they are one file.
            var twin: [String: String] = [:]
            for n in rn.filter({ !lset.contains(raw($0)) }).sorted().reversed() { twin[foldedName(n)] = n }
            var taken = Set<[UInt8]>()
            for name in ln.filter({ !rset.contains(raw($0)) }).sorted() {
                guard let other = twin[foldedName(name)] else { continue }
                taken.insert(raw(name)); taken.insert(raw(other))
                if let m = match, !m(name) || !m(other) { continue }
                let a = try side(l.appendingPathComponent(name)).map(totals), b = try side(r.appendingPathComponent(other)).map(totals)
                rows.append(CompareRow(relativePath: rel.isEmpty ? name : rel + "/" + name, left: a, right: b, status: .typeConflict))
            }
            var seen = Set<[UInt8]>()
            for name in (ln + rn).filter({ !taken.contains(raw($0)) && seen.insert(raw($0)).inserted }).sorted() {
                try Task.checkCancellation()
                let relPath = rel.isEmpty ? name : rel + "/" + name
                let a = lset.contains(raw(name)) ? side(l.appendingPathComponent(name)) : nil
                let b = rset.contains(raw(name)) ? side(r.appendingPathComponent(name)) : nil
                switch (a, b) {
                case (let a?, nil):
                    if let m = match, a.kind != .directory, !m(name) { continue }
                    rows.append(CompareRow(relativePath: relPath, left: try totals(a), right: nil, status: .leftOnly))
                case (nil, let b?):
                    if let m = match, b.kind != .directory, !m(name) { continue }
                    rows.append(CompareRow(relativePath: relPath, left: nil, right: try totals(b), status: .rightOnly))
                case (let a?, let b?):
                    if a.kind == .directory, b.kind == .directory { if options.recursive { stack.append(relPath) }; continue }
                    if let m = match, a.kind != .directory, b.kind != .directory, !m(name) { continue }
                    let st = try status(a, b, options, reader, isPlaceholder)
                    // A folder facing a file keeps its real subtree totals, never a misleading 0 files.
                    rows.append(CompareRow(relativePath: relPath, left: st == .typeConflict ? try totals(a) : a, right: st == .typeConflict ? try totals(b) : b, status: st))
                case (nil, nil): break
                }
            }
        }
        rows.sort { ($0.relativePath.lowercased(), $0.relativePath) < ($1.relativePath.lowercased(), $1.relativePath) }
        return CompareResult(left: left, right: right, options: options, rows: rows)
    }

    /// Case-insensitive, canonical-equivalence key (not diacritic-insensitive: `e.txt` and `é.txt` stay different).
    private static func foldedName(_ n: String) -> String { n.precomposedStringWithCanonicalMapping.lowercased() }

    private static func names(_ dir: URL, hidden: Bool) -> [String] {
        ((try? FileManager().contentsOfDirectory(atPath: dir.path)) ?? []).filter { hidden || !$0.hasPrefix(".") }
    }

    private static func side(_ url: URL) -> CompareSide? {
        guard let i = try? FileInfo.read(url) else { return nil }
        let target = i.kind == .symlink ? try? FileManager().destinationOfSymbolicLink(atPath: url.path) : nil
        return CompareSide(url: url, kind: i.kind, size: i.mark.size, modified: i.mark.modified,
                           items: i.kind == .directory ? 0 : 1, linkTarget: target)
    }

    /// A one-sided folder becomes one row with the totals of its whole subtree.
    private static func totals(_ s: CompareSide) throws -> CompareSide {
        guard s.kind == .directory else { return s }
        var items = 0, bytes: Int64 = 0
        var stack = [s.url]
        let fm = FileManager()
        while let d = stack.popLast() {
            try Task.checkCancellation()
            for n in (try? fm.contentsOfDirectory(atPath: d.path)) ?? [] {
                let u = d.appendingPathComponent(n)
                guard let i = try? FileInfo.read(u) else { continue }
                if i.kind == .directory { stack.append(u) } else { items += 1; bytes += i.mark.size }
            }
        }
        return CompareSide(url: s.url, kind: .directory, size: bytes, modified: s.modified, items: items, linkTarget: nil)
    }

    private static func status(_ a: CompareSide, _ b: CompareSide, _ o: CompareOptions,
                               _ reader: any ChunkReader, _ isPlaceholder: @Sendable (URL) -> Bool) throws -> CompareStatus {
        if a.kind != b.kind { return .typeConflict }
        if a.kind == .symlink { return a.linkTarget == b.linkTarget ? .equal : .typeConflict }
        if a.size != b.size { return .different }                       // no I/O for different sizes
        if o.byContent, !isPlaceholder(a.url), !isPlaceholder(b.url) { return try sameContent(a.url, b.url, size: a.size, reader) ? .equal : .different }
        if o.ignoreDate || abs(a.modified.timeIntervalSince(b.modified)) <= o.tolerance { return .equal }
        return .different
    }

    /// Equal sizes only. Stops at the first differing chunk; checks for cancellation before every chunk.
    static func sameContent(_ a: URL, _ b: URL, size: Int64, _ reader: any ChunkReader) throws -> Bool {
        var offset: Int64 = 0
        while offset < size {
            try Task.checkCancellation()
            let n = Int(min(Int64(chunkSize), size - offset))
            let x: Data, y: Data
            do { x = try reader.read(a, offset: offset, length: n); y = try reader.read(b, offset: offset, length: n) }
            catch { throw CoreError.from(error, path: a.path) }
            if x != y { return false }
            offset += Int64(n)
        }
        return true
    }
}

/// Which rows the table shows (V13-AC-46). Hidden rows keep their direction but are not applied.
public struct CompareShow: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let equal = CompareShow(rawValue: 1), different = CompareShow(rawValue: 2)
    public static let leftOnly = CompareShow(rawValue: 4), rightOnly = CompareShow(rawValue: 8)
    public static let all: CompareShow = [.equal, .different, .leftOnly, .rightOnly]
    public static let changes: CompareShow = [.different, .leftOnly, .rightOnly]
}

public struct CompareResult: Sendable {
    public let left: URL, right: URL, options: CompareOptions
    public let rows: [CompareRow]
    public private(set) var mode = SyncMode.updateBoth
    public var show = CompareShow.changes
    private var overrides: [String: SyncDirection] = [:]

    init(left: URL, right: URL, options: CompareOptions, rows: [CompareRow]) {
        self.left = left; self.right = right; self.options = options; self.rows = rows
    }

    /// Changing the mode drops the user's per-row choices: they may not be valid in the new mode.
    public mutating func setMode(_ m: SyncMode) { mode = m; overrides = [:] }

    public func direction(of row: CompareRow) -> SyncDirection {
        overrides[row.id] ?? SyncPlanner.defaultDirection(row, mode: mode)
    }

    /// An invalid choice (`→` without a left item, `trash` outside mirror mode, anything but skip on a type conflict) is refused.
    public mutating func setDirection(_ d: SyncDirection, for id: String) throws(CoreError) {
        guard let row = rows.first(where: { $0.id == id }) else { throw .notFound(id) }
        guard SyncPlanner.allowedDirections(row, mode: mode).contains(d) else { throw .unsupported("direction \(d.rawValue)") }
        overrides[id] = d
    }

    public func visibleRows(show: CompareShow) -> [CompareRow] {
        rows.filter { r in
            switch r.status {
            case .equal: show.contains(.equal)
            case .different, .typeConflict: show.contains(.different)
            case .leftOnly: show.contains(.leftOnly)
            case .rightOnly: show.contains(.rightOnly)
            }
        }
    }
    public var visibleRows: [CompareRow] { visibleRows(show: show) }
}
