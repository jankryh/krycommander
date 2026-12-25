import Foundation

public struct ContentSearchSpec: Sendable, Equatable {
    public var text: String
    public var regex = false, caseSensitive = false, wholeWord = false
    /// Name filter like the name search: substring or glob, `;`-separated list. Empty = every file.
    public var nameFilter = ""
    public var recursive = true, includeHidden = false
    public var maxFileSize: Int64 = 16 * 1024 * 1024
    public var maxHits = 5_000
    public init(text: String) { self.text = text }
}

/// One matching line. `ranges` are character offsets into `snippet`.
public struct ContentHit: Sendable, Equatable {
    public let url: URL
    public let line: Int
    public let ranges: [Range<Int>]
    public let snippet: String
}

public enum SkipReason: Sendable, Equatable { case binary, tooLarge, notDownloaded, regexTimeout }

public enum ContentEvent: Sendable, Equatable {
    case hit(ContentHit)
    case skipped(URL, SkipReason)
    case finished(searched: Int, skipped: Int)
    case truncated          // `maxHits` reached; always the last event
}

/// A validated, compiled search. Hold it inside one task (the regex object is not shared across threads).
public struct CompiledContentSearch {
    let regex: NSRegularExpression
    /// Plain-text search (escaped pattern, optionally whole-word): linear, so no per-line deadline applies.
    var literal = false
}

/// Grep over a folder tree (V14-AC-01..06). Never follows symlinks, never opens an iCloud placeholder (ADR 0013).
public enum ContentSearch {
    public static let sniffBytes = 8192
    public static let snippetLength = 200
    public static let maxPatternLength = 500
    /// A line whose regex match runs longer than this is given up (no ReDoS hang); ICU polls the progress block while matching.
    public static let regexLineBudget: TimeInterval = 0.05
    /// A file is given up (skipped as `.regexTimeout`) once this many lines in a row ran out of `regexLineBudget`.
    /// Counts give-ups, not wall time: a large file of ordinary lines never trips it, whatever the CPU speed; a stray stalled line does not either.
    public static let regexFileTimeouts = 3
    /// A file is also given up once this many lines in total ran out of budget, consecutive or not (bounds CPU per file).
    public static let regexFileTimeoutsTotal = 20
    static let maxRangesPerLine = 100

    public static func compile(_ spec: ContentSearchSpec) throws(CoreError) -> CompiledContentSearch {
        guard !spec.text.isEmpty, spec.text.count <= maxPatternLength else { throw .invalidPattern(spec.text) }
        var p = spec.regex ? spec.text : NSRegularExpression.escapedPattern(for: spec.text)
        if spec.wholeWord { p = #"(?<![\p{L}\p{N}_])(?:"# + p + #")(?![\p{L}\p{N}_])"# }
        do { return CompiledContentSearch(regex: try NSRegularExpression(pattern: p, options: spec.caseSensitive ? [] : [.caseInsensitive]),
                                          literal: !spec.regex) }
        catch { throw .invalidPattern(spec.text) }
    }

    public static func search(root: URL, spec: ContentSearchSpec, reader: any ChunkReader = FileChunkReader(),
                              isPlaceholder: @escaping @Sendable (URL) -> Bool = { _ in false }) -> AsyncThrowingStream<ContentEvent, any Error> {
        AsyncThrowingStream { cont in
            let task = Task.detached {
                do {
                    let out = try walk(root: root, spec: spec, reader: reader, isPlaceholder: isPlaceholder,
                                       shouldStop: { Task.isCancelled }, emit: { cont.yield($0) })
                    if Task.isCancelled { cont.finish(throwing: CancellationError()); return }
                    cont.yield(.finished(searched: out.searched, skipped: out.skipped))
                    if out.truncated { cont.yield(.truncated) }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    public struct Outcome: Sendable, Equatable { public var searched = 0, skipped = 0, truncated = false, stopped = false }

    /// Synchronous walk (testable without concurrency). Emits hits and skips; the caller adds `.finished` / `.truncated`.
    /// `shouldStop` is polled per folder, per file and per line (every 1,024 lines for a plain search); `stopped` is then true.
    public static func walk(root: URL, spec: ContentSearchSpec, reader: any ChunkReader = FileChunkReader(),
                            isPlaceholder: (URL) -> Bool, shouldStop: () -> Bool,
                            emit: (ContentEvent) -> Void) throws(CoreError) -> Outcome {
        try walk(root: root, spec: spec, reader: reader, isPlaceholder: isPlaceholder, shouldStop: shouldStop,
                 lineBudget: regexLineBudget, emit: emit)
    }

    /// Same walk with an injectable regex line budget (tests only; the app cannot pass a zero or negative one).
    static func walk(root: URL, spec: ContentSearchSpec, reader: any ChunkReader = FileChunkReader(),
                     isPlaceholder: (URL) -> Bool, shouldStop: () -> Bool,
                     lineBudget: TimeInterval, emit: (ContentEvent) -> Void) throws(CoreError) -> Outcome {
        let compiled = try compile(spec)                      // before any file is touched
        let names = spec.nameFilter.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.map { FilterQuery($0) }
        let fm = FileManager()
        var out = Outcome(), hits = 0
        var stack = [root]
        while let dir = stack.popLast() {
            if shouldStop() { out.stopped = true; return out }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }   // unreadable: skipped
            var subdirs: [URL] = []
            for n in entries.sorted() {
                if shouldStop() { out.stopped = true; return out }
                let u = dir.appendingPathComponent(n)
                let legacyHolder = n.hasPrefix(".") && n.hasSuffix(".icloud") && n.count > 8        // `.x.txt.icloud`
                if !spec.includeHidden, n.hasPrefix("."), !legacyHolder { continue }
                guard let info = try? FileInfo.read(u) else { continue }
                if info.kind == .directory { if spec.recursive { subdirs.append(u) }; continue }
                guard info.kind == .file else { continue }                                           // symlinks: never grepped
                let real = legacyHolder ? String(n.dropFirst().dropLast(7)) : n
                if !names.isEmpty, !names.contains(where: { $0.matches(real) }) { continue }
                if legacyHolder || isPlaceholder(u) { out.skipped += 1; emit(.skipped(u, .notDownloaded)); continue }
                if info.mark.size > spec.maxFileSize { out.skipped += 1; emit(.skipped(u, .tooLarge)); continue }   // checked before reading
                guard let text = readText(u, size: info.mark.size, reader: reader) else {
                    out.skipped += 1; emit(.skipped(u, .binary)); continue
                }
                out.searched += 1
                var lineNo = 0, timedOut = false, lineTimeouts = 0, stalledTotal = 0
                for line in lines(of: text) {
                    lineNo += 1
                    if spec.regex || lineNo % 1024 == 0, shouldStop() { out.stopped = true; return out }
                    var gaveUp = false
                    let h = grep(line, lineNo, in: u, compiled, gaveUp: &gaveUp, budget: lineBudget)
                    if gaveUp {
                        lineTimeouts += 1; stalledTotal += 1
                        if lineTimeouts >= regexFileTimeouts || stalledTotal >= regexFileTimeoutsTotal { timedOut = true; break }
                    } else { lineTimeouts = 0 }
                    guard let h else { continue }
                    emit(.hit(h)); hits += 1
                    if hits >= spec.maxHits { out.truncated = true; return out }
                }
                if timedOut { out.searched -= 1; out.skipped += 1; emit(.skipped(u, .regexTimeout)) }
            }
            stack.append(contentsOf: subdirs.reversed())
        }
        return out
    }

    /// nil = binary (NUL in the first 8 KiB, not UTF-16 with BOM) or undecodable.
    static func readText(_ u: URL, size: Int64, reader: any ChunkReader) -> String? {
        guard let head = try? reader.read(u, offset: 0, length: sniffBytes) else { return nil }
        let utf16 = head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF])
        if !utf16, head.contains(0) { return nil }
        let data = Int64(head.count) >= size ? head : ((try? reader.read(u, offset: 0, length: Int(size))) ?? Data())
        guard case .text(let d) = TextDecoding.decode(data, limit: Int.max, legacyFallback: true) else { return nil }
        return d.text
    }

    /// `\n`, `\r\n` and `\r` all end a line.
    static func lines(of text: String) -> [Substring] {
        var out: [Substring] = []
        var start = text.startIndex, i = start
        let u = text.unicodeScalars
        while i < u.endIndex {
            let c = u[i]
            if c == "\n" || c == "\r" {
                out.append(text[start..<i])
                var j = u.index(after: i)
                if c == "\r", j < u.endIndex, u[j] == "\n" { j = u.index(after: j) }
                start = j; i = j
            } else { i = u.index(after: i) }
        }
        if start < text.endIndex { out.append(text[start...]) }
        return out
    }

    static func grep(_ line: Substring, _ no: Int, in url: URL, _ c: CompiledContentSearch,
                       gaveUp: inout Bool, budget: TimeInterval = regexLineBudget) -> ContentHit? {
        let s = String(line)
        let ns = NSRange(s.startIndex..., in: s)
        var found: [NSRange] = [], timedOut = false
        let deadline = Date().addingTimeInterval(budget)
        // Only a user regex can backtrack catastrophically. A literal search never times out, and a timed-out
        // regex keeps the matches it already found (a descheduled thread must not make real hits disappear).
        let options: NSRegularExpression.MatchingOptions = c.literal ? [] : [.reportProgress]
        c.regex.enumerateMatches(in: s, options: options, range: ns) { m, flags, stop in
            if flags.contains(.progress) { if Date() > deadline { stop.pointee = true; timedOut = true }; return }
            if let r = m?.range, r.length > 0, found.count < maxRangesPerLine { found.append(r) }
        }
        gaveUp = timedOut
        guard !found.isEmpty else { return nil }
        let chars = Array(s)
        let ranges: [Range<Int>] = found.compactMap { r in
            Range(r, in: s).map { s.distance(from: s.startIndex, to: $0.lowerBound)..<s.distance(from: s.startIndex, to: $0.upperBound) }
        }
        guard let first = ranges.first else { return nil }
        if chars.count <= snippetLength { return ContentHit(url: url, line: no, ranges: ranges, snippet: s) }
        // Window of 198 characters around the first match, `…` on each cut side: 200 at most.
        let room = snippetLength - 2
        let lo = min(max(0, first.lowerBound - max(0, room - first.count) / 2), chars.count - room)
        let hi = lo + room
        let pre = lo > 0 ? "…" : "", post = hi < chars.count ? "…" : ""
        let shift = pre.count - lo
        let clipped = ranges.compactMap { r -> Range<Int>? in
            let a = max(r.lowerBound, lo), b = min(r.upperBound, hi)
            return a < b ? (a + shift)..<(b + shift) : nil
        }
        return ContentHit(url: url, line: no, ranges: clipped, snippet: pre + String(chars[lo..<hi]) + post)
    }
}
