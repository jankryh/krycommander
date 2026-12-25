import Foundation

public struct CompareLimits: Sendable, Equatable {
    public var maxBytes = 2 * 1024 * 1024, maxLines = 50_000
    public init() {}
}

/// What the compare window shows (V14-AC-14).
public enum PreparedCompare: Sendable, Equatable {
    case text(DiffResult)
    case tooLarge
    /// nil = identical; otherwise the 0-based offset of the first differing byte (the shorter size for an equal prefix).
    case binary(firstDifference: Int64?)
    case notDownloaded
}

public enum FileCompare {
    public static func prepare(left: URL, right: URL, options: DiffOptions = DiffOptions(), reader: any ChunkReader = FileChunkReader(),
                               limits: CompareLimits = CompareLimits(),
                               isPlaceholder: @Sendable (URL) -> Bool = { _ in false }) async throws -> PreparedCompare {
        if isPlaceholder(left) || isPlaceholder(right) { return .notDownloaded }
        try Task.checkCancellation()
        let ls = try size(left), rs = try size(right)           // sizes first: nothing is read before the limit check
        let heads = try [left, right].map { try read($0, 0, ContentSearch.sniffBytes, reader) }
        let binary = heads.contains { h in !(h.starts(with: [0xFF, 0xFE]) || h.starts(with: [0xFE, 0xFF])) && h.contains(0) }
        if binary { return .binary(firstDifference: try firstDifference(left, right, ls, rs, reader)) }
        if ls > Int64(limits.maxBytes) || rs > Int64(limits.maxBytes) { return .tooLarge }
        let texts = try [(left, ls), (right, rs)].map { u, n -> String in
            try Task.checkCancellation()
            guard case .text(let d) = TextDecoding.decode(try read(u, 0, Int(n), reader), limit: Int.max, legacyFallback: true) else { return "\u{0}" }
            return d.text
        }
        if texts.contains("\u{0}") { return .binary(firstDifference: try firstDifference(left, right, ls, rs, reader)) }
        if texts.contains(where: { lineCount($0) > limits.maxLines }) { return .tooLarge }
        try Task.checkCancellation()
        return .text(try TextDiff.diff(left: texts[0], right: texts[1], options: options, shouldStop: { Task.isCancelled }))
    }

    static func lineCount(_ s: String) -> Int { s.utf8.reduce(into: 1) { if $1 == 10 { $0 += 1 } } }

    static func size(_ u: URL) throws -> Int64 {
        do { return try FileInfo.read(u).mark.size } catch { throw CoreError.from(error, path: u.path) }
    }
    static func read(_ u: URL, _ offset: Int64, _ n: Int, _ r: any ChunkReader) throws -> Data {
        do { return try r.read(u, offset: offset, length: n) } catch { throw CoreError.from(error, path: u.path) }
    }

    /// Chunked compare (any size); stops at the first differing chunk and checks for cancellation before every chunk.
    static func firstDifference(_ a: URL, _ b: URL, _ sa: Int64, _ sb: Int64, _ r: any ChunkReader) throws -> Int64? {
        let common = min(sa, sb)
        var offset: Int64 = 0
        while offset < common {
            try Task.checkCancellation()
            let n = Int(min(Int64(FolderCompare.chunkSize), common - offset))
            let x = try read(a, offset, n, r), y = try read(b, offset, n, r)
            if x != y {
                let i = zip(x, y).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(x.count, y.count)
                return offset + Int64(i)
            }
            offset += Int64(n)
        }
        return sa == sb ? nil : common
    }
}

/// The two files a Compare Files command works on (V14-AC-15).
public enum CompareTargets {
    public struct Pane: Sendable {
        public let marked: [Entry], cursor: Entry?
        public init(marked: [Entry], cursor: Entry?) { self.marked = marked; self.cursor = cursor }
    }

    /// Two marked in the active pane (visible order), else one marked in each pane, else the two cursor files.
    /// Returns (left file, right file) in screen order for the cursor / one-each cases.
    public static func resolve(active: Pane, other: Pane, activeIsLeft: Bool) throws(CoreError) -> (left: URL, right: URL) {
        func files(_ e: [Entry?]) throws(CoreError) -> [URL] {
            guard e.allSatisfy({ $0 != nil }) else { throw .compareTargets("missing") }
            for x in e.compactMap({ $0 }) where x.kind == .directory || x.name == ".." { throw .compareTargets(x.name) }
            return e.compactMap { $0 }.map(\.url)
        }
        if active.marked.count > 2 { throw .compareTargets("3+") }
        if active.marked.count == 2 { let f = try files(active.marked); return (f[0], f[1]) }
        let mine: Entry?, theirs: Entry?
        if active.marked.count == 1, other.marked.count == 1 { (mine, theirs) = (active.marked[0], other.marked[0]) }
        else { (mine, theirs) = (active.cursor, other.cursor) }
        let f = try files([mine, theirs])
        return activeIsLeft ? (f[0], f[1]) : (f[1], f[0])
    }
}
