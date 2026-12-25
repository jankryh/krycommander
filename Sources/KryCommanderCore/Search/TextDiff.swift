import Foundation

public struct DiffOptions: Sendable, Equatable {
    public var ignoreWhitespace = false
    public init(ignoreWhitespace: Bool = false) { self.ignoreWhitespace = ignoreWhitespace }
}

public enum DiffKind: Sendable, Equatable { case equal, insert, delete, changed }

/// One aligned row: `left` / `right` are 1-based line numbers, nil = an empty cell on that side.
public struct DiffRow: Sendable, Equatable {
    public let kind: DiffKind
    public let left: Int?, right: Int?
}

public struct DiffResult: Sendable, Equatable {
    public let rows: [DiffRow]
    public let lineEndingsDiffer: Bool
    /// The compared lines without endings (1-based row numbers index into them).
    public let leftLines: [String], rightLines: [String]
    /// Index of the first row of each non-equal run.
    public let blocks: [Int]
    public var changeCount: Int { blocks.count }

    init(rows: [DiffRow], lineEndingsDiffer: Bool, left: [String] = [], right: [String] = []) {
        leftLines = left; rightLines = right
        self.rows = rows; self.lineEndingsDiffer = lineEndingsDiffer
        blocks = rows.indices.filter { rows[$0].kind != .equal && ($0 == 0 || rows[$0 - 1].kind == .equal) }
    }
    /// The next block start after row `row`, nil past the last (no wrap).
    public func next(after row: Int) -> Int? { blocks.first { $0 > row } }
    public func previous(before row: Int) -> Int? { blocks.last { $0 < row } }
}

/// Line diff over Swift's `CollectionDifference` (Myers), after trimming the common prefix and suffix (V14-AC-10..13).
public enum TextDiff {
    public static let inlineLimit = 1_000
    /// Most edits (inserted + removed lines) the Myers search follows: time O((N+M)·D), memory about D² Int32.
    static let maxEdits = 2_000

    public static func diff(left: String, right: String, options: DiffOptions = DiffOptions()) -> DiffResult {
        try! diff(left: left, right: right, options: options, shouldStop: { false })   // cannot throw without a stop
    }

    /// `shouldStop` is polled once per edit level; true throws `CancellationError`.
    public static func diff(left: String, right: String, options: DiffOptions = DiffOptions(),
                            shouldStop: () -> Bool) throws -> DiffResult {
        let (l, lcrlf) = split(left), (r, rcrlf) = split(right)
        func key(_ s: String) -> String { options.ignoreWhitespace ? s.filter { !$0.isWhitespace } : s }
        let lk = l.map(key), rk = r.map(key)
        var pre = 0
        while pre < lk.count, pre < rk.count, lk[pre] == rk[pre] { pre += 1 }
        var suf = 0
        while suf < lk.count - pre, suf < rk.count - pre, lk[lk.count - 1 - suf] == rk[rk.count - 1 - suf] { suf += 1 }
        let lm = Array(lk[pre..<(lk.count - suf)]), rm = Array(rk[pre..<(rk.count - suf)])
        // Lines become integers once; Myers gives up past `maxEdits` and the middle is shown as one replaced block
        // (shortcut: coarse, but the work is bounded for any input).
        var ids: [String: Int] = [:]
        func id(_ k: String) -> Int { if let i = ids[k] { return i }; ids[k] = ids.count; return ids.count - 1 }
        let la = lm.map(id), ra = rm.map(id)
        let (removed, inserted) = try myers(la, ra, shouldStop: shouldStop) ?? (Set(0..<lm.count), Set(0..<rm.count))

        var rows: [DiffRow] = (0..<pre).map { DiffRow(kind: .equal, left: $0 + 1, right: $0 + 1) }
        var i = 0, j = 0
        while i < lm.count || j < rm.count {
            if i < lm.count, j < rm.count, !removed.contains(i), !inserted.contains(j) {
                rows.append(DiffRow(kind: .equal, left: pre + i + 1, right: pre + j + 1)); i += 1; j += 1; continue
            }
            // A change block: the removed and inserted lines up to the next common line, paired in order.
            var dels: [Int] = [], ins: [Int] = []
            while i < lm.count, removed.contains(i) { dels.append(pre + i + 1); i += 1 }
            while j < rm.count, inserted.contains(j) { ins.append(pre + j + 1); j += 1 }
            for k in 0..<max(dels.count, ins.count) {
                let a = k < dels.count ? dels[k] : nil, b = k < ins.count ? ins[k] : nil
                rows.append(DiffRow(kind: a != nil && b != nil ? .changed : a != nil ? .delete : .insert, left: a, right: b))
            }
        }
        let (ltail, rtail) = (lk.count - suf, rk.count - suf)
        for k in 0..<suf { rows.append(DiffRow(kind: .equal, left: ltail + k + 1, right: rtail + k + 1)) }
        return DiffResult(rows: rows, lineEndingsDiffer: !l.isEmpty && !r.isEmpty && lcrlf != rcrlf, left: l, right: r)
    }

    /// Myers' O(ND) edit script as (removed indices of `a`, inserted indices of `b`); nil when it needs more than `maxEdits`.
    static func myers(_ a: [Int], _ b: [Int], shouldStop: () -> Bool) throws -> (Set<Int>, Set<Int>)? {
        let n = a.count, m = b.count
        let cap = min(n + m, maxEdits), off = cap
        var v = [Int](repeating: 0, count: 2 * cap + 2)
        var trace: [[Int32]] = []                                  // v before level d, for k in -d...d
        for d in 0...cap {
            if shouldStop() { throw CancellationError() }
            trace.append(v[(off - d)...(off + d)].map(Int32.init))
            for k in stride(from: -d, through: d, by: 2) {
                var x = (k == -d || (k != d && v[off + k - 1] < v[off + k + 1])) ? v[off + k + 1] : v[off + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] { x += 1; y += 1 }
                v[off + k] = x
                guard x >= n, y >= m else { continue }
                var removed = Set<Int>(), inserted = Set<Int>()
                var (cx, cy) = (n, m)
                for e in stride(from: d, to: 0, by: -1) {
                    let t = trace[e], kk = cx - cy
                    func at(_ j: Int) -> Int { Int(t[j + e]) }
                    let down = kk == -e || (kk != e && at(kk - 1) < at(kk + 1))
                    let pk = down ? kk + 1 : kk - 1
                    let px = at(pk), py = px - pk
                    if down { inserted.insert(py) } else { removed.insert(px) }
                    (cx, cy) = (px, py)
                }
                return (removed, inserted)
            }
        }
        return nil
    }

    /// Lines without their ending; `crlf` = the text uses `\r\n` (any `\r\n` at all).
    static func split(_ text: String) -> ([String], crlf: Bool) {
        if text.isEmpty { return ([], false) }
        let crlf = text.contains("\r\n")
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return (lines, crlf)
    }

    /// Character ranges (grapheme clusters) that differ between two lines: (in `old`, in `new`).
    /// Lines over `inlineLimit` characters return the whole line on both sides.
    public static func inlineRanges(old: String, new: String) -> (old: [Range<Int>], new: [Range<Int>]) {
        let a = Array(old), b = Array(new)
        if a.count > inlineLimit || b.count > inlineLimit { return (a.isEmpty ? [] : [0..<a.count], b.isEmpty ? [] : [0..<b.count]) }
        let d = b.difference(from: a)
        func ranges(_ idx: [Int]) -> [Range<Int>] {
            var out: [Range<Int>] = []
            for i in idx.sorted() { if let last = out.last, last.upperBound == i { out[out.count - 1] = last.lowerBound..<(i + 1) } else { out.append(i..<(i + 1)) } }
            return out
        }
        var rem: [Int] = [], ins: [Int] = []
        for c in d { switch c { case .remove(let o, _, _): rem.append(o); case .insert(let o, _, _): ins.append(o) } }
        return (ranges(rem), ranges(ins))
    }
}
