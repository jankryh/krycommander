import Foundation

public enum ChecksumDigest: Sendable, Equatable { case hex(String), notDownloaded }

public enum Checksum {
    public static let chunkSize = 1 << 20

    /// Streams the file in 1 MiB chunks through the provider's hasher. A placeholder is never opened. `progress` gets the bytes of
    /// each chunk; `shouldStop` is polled per chunk (default: the task is cancelled) and true throws `CancellationError`.
    public static func compute(_ url: URL, algorithm: ChecksumAlgorithm = .sha256, provider: any DigestProvider = PortableDigestProvider(),
                               reader: any ChunkReader = FileChunkReader(), isPlaceholder: @Sendable (URL) -> Bool = { _ in false },
                               shouldStop: () -> Bool = { Task.isCancelled },
                               progress: (Int64) -> Void = { _ in }) throws -> ChecksumDigest {
        if isPlaceholder(url) { return .notDownloaded }
        var hasher = try provider.hasher(algorithm)
        var offset: Int64 = 0
        while true {
            if shouldStop() { throw CancellationError() }
            let chunk = try reader.read(url, offset: offset, length: chunkSize)
            if chunk.isEmpty { break }
            chunk.withUnsafeBytes { hasher.update($0) }
            offset += Int64(chunk.count)
            progress(Int64(chunk.count))
        }
        return .hex(hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    public struct Row: Sendable, Equatable {
        public enum Status: Sendable, Equatable { case digest(String), notDownloaded, failed(String) }
        public let path: String, status: Status
    }

    /// Files under `targets` (folders walked iteratively, symlinks skipped), as `(url, path relative to base)` sorted by path.
    public static func collect(_ targets: [URL], base: URL, shouldStop: () -> Bool = { false }) throws -> [(url: URL, path: String)] {
        let b = base.standardizedFileURL.path
        func rel(_ u: URL) -> String {
            let p = u.standardizedFileURL.path
            return p.hasPrefix(b + "/") ? String(p.dropFirst(b.count + 1)) : u.lastPathComponent
        }
        var out: [(URL, String)] = [], stack = targets, seen = Set<String>()
        while let u = stack.popLast() {
            if shouldStop() { throw CancellationError() }
            guard seen.insert(u.standardizedFileURL.path).inserted, let info = try? FileInfo.read(u) else { continue }
            switch info.kind {
            case .file: out.append((u, rel(u)))
            case .symlink: continue
            case .directory:
                for n in (try? FileManager().contentsOfDirectory(atPath: u.path)) ?? [] { stack.append(u.appendingPathComponent(n)) }
            }
        }
        return out.sorted { $0.1 < $1.1 }.map { (url: $0.0, path: $0.1) }
    }

    /// All files one after the other; `progress(doneBytes, totalBytes)`. An unreadable file is a `.failed` row, not a failure of the job.
    public static func compute(files: [(url: URL, path: String)], algorithm: ChecksumAlgorithm, provider: any DigestProvider,
                               reader: any ChunkReader = FileChunkReader(), isPlaceholder: @Sendable (URL) -> Bool = { _ in false },
                               shouldStop: () -> Bool = { Task.isCancelled },
                               progress: (Int64, Int64) -> Void = { _, _ in }) throws -> [Row] {
        let total = files.reduce(Int64(0)) { $0 + ((try? FileInfo.read($1.url).mark.size) ?? 0) }
        var done: Int64 = 0, rows: [Row] = []
        progress(0, total)
        for f in files {
            do {
                switch try compute(f.url, algorithm: algorithm, provider: provider, reader: reader, isPlaceholder: isPlaceholder,
                                   shouldStop: shouldStop, progress: { done += $0; progress(done, total) }) {
                case .hex(let h): rows.append(Row(path: f.path, status: .digest(h)))
                case .notDownloaded: rows.append(Row(path: f.path, status: .notDownloaded))
                }
            } catch is CancellationError { throw CancellationError() }
            catch let e as CoreError { if case .unsupported = e { throw e }; rows.append(Row(path: f.path, status: .failed(e.localizationKey))) }
            catch { rows.append(Row(path: f.path, status: .failed("error.io"))) }
        }
        return rows
    }
}

public struct SumsEntry: Sendable, Equatable {
    public let line: Int, hex: String, path: String
    /// Absolute path or a `..` component: never read.
    public let unsafe: Bool
}

public struct ParsedSums: Sendable, Equatable {
    public let algorithm: ChecksumAlgorithm?
    public let entries: [SumsEntry]
    /// 1-based numbers of lines that are neither blank, a comment nor a valid sum line.
    public let malformed: [Int]
}

public enum ChecksumFile {
    public static let maxLineLength = 4096

    /// `<lowercase hex>␠␠<path>` per line, sorted by path, `\n`. A path with a backslash or newline is written GNU style (`\hex  esc\\aped`).
    public static func render(_ rows: [(path: String, hex: String)], algorithm: ChecksumAlgorithm) -> String {
        rows.sorted { $0.path < $1.path }.map { r in
            let esc = r.path.contains("\\") || r.path.contains("\n")
            let p = esc ? r.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n") : r.path
            return (esc ? "\\" : "") + r.hex.lowercased() + "  " + p + "\n"
        }.joined()
    }

    /// `a.txt.sha256` for one file, `<folder>.sha256` for several; `Name 2.sha256` when taken (`existing` = names in the folder).
    public static func name(forTargets names: [String], folderName: String, algorithm: ChecksumAlgorithm, existing: Set<String>) -> String {
        let base = names.count == 1 ? names[0] : folderName
        return Naming.uniqueName(base + "." + algorithm.fileExtension, existing: existing)
    }

    public static func fileName(for targets: [URL], in folder: URL, algorithm: ChecksumAlgorithm) -> String {
        let existing = Set((try? FileManager().contentsOfDirectory(atPath: folder.path)) ?? [])
        return name(forTargets: targets.map(\.lastPathComponent), folderName: folder.lastPathComponent, algorithm: algorithm, existing: existing)
    }

    static func isUnsafe(_ path: String) -> Bool {
        path.hasPrefix("/") || path.hasPrefix("~") || path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
            || (path.count >= 2 && path.dropFirst().first == ":")   // `C:\…`
    }

    private static func unescape(_ s: Substring) -> String? {
        var out = "", it = s.makeIterator()
        while let c = it.next() {
            guard c == "\\" else { out.append(c); continue }
            switch it.next() { case "\\": out.append("\\"); case "n": out.append("\n"); default: return nil }
        }
        return out
    }

    /// Algorithm: from the file extension, else from the BSD tag or the hex length of the first line.
    public static func parse(_ text: String, fileName: String) -> ParsedSums {
        struct Raw { let line: Int, hex: String, path: String, tag: ChecksumAlgorithm? }
        var raws: [Raw] = [], bad: [Int] = []
        // "\r\n" is one Character in Swift, so normalise before splitting
        for (i, full) in (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text).replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").enumerated() {
            let n = i + 1
            var line = Substring(full)
            if line.hasSuffix("\r") { line = line.dropLast() }
            if line.allSatisfy(\.isWhitespace) || line.hasPrefix("#") { continue }
            if line.count > maxLineLength || line.unicodeScalars.contains(where: { $0.value == 0 }) { bad.append(n); continue }
            if let r = parseBSD(line) { raws.append(Raw(line: n, hex: r.hex, path: r.path, tag: r.tag)); continue }
            var escaped = false
            if line.hasPrefix("\\") { escaped = true; line = line.dropFirst() }
            let hex = line.prefix { $0.isHexDigit }
            let rest = line.dropFirst(hex.count)
            guard !hex.isEmpty, rest.count >= 3, rest.first == " ", rest[rest.index(after: rest.startIndex)] == " " || rest[rest.index(after: rest.startIndex)] == "*" else { bad.append(n); continue }
            let rawPath = rest.dropFirst(2)
            guard let path = escaped ? unescape(rawPath) : String(rawPath), !path.isEmpty else { bad.append(n); continue }
            raws.append(Raw(line: n, hex: hex.lowercased(), path: path, tag: nil))
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        let algorithm = ChecksumAlgorithm(rawValue: ext) ?? raws.first?.tag ?? raws.first.flatMap { ChecksumAlgorithm.fromHexLength($0.hex.count) }
        var entries: [SumsEntry] = []
        for r in raws {
            guard let a = algorithm, r.hex.count == a.hexLength, r.tag == nil || r.tag == a else { bad.append(r.line); continue }
            entries.append(SumsEntry(line: r.line, hex: r.hex, path: r.path, unsafe: isUnsafe(r.path)))
        }
        return ParsedSums(algorithm: algorithm, entries: entries, malformed: bad.sorted())
    }

    /// `SHA256 (path) = hex`
    private static func parseBSD(_ line: Substring) -> (hex: String, path: String, tag: ChecksumAlgorithm)? {
        guard let tag = ChecksumAlgorithm.allCases.first(where: { line.hasPrefix($0.bsdTag + " (") }),
              let eq = line.range(of: ") = ", options: .backwards) else { return nil }
        let path = line[line.index(line.startIndex, offsetBy: tag.bsdTag.count + 2)..<eq.lowerBound]
        let hex = line[eq.upperBound...]
        guard !path.isEmpty, !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
        return (hex.lowercased(), String(path), tag)
    }
}

public enum VerifyStatus: String, Sendable, Equatable { case pass, fail, missing, notDownloaded, unsafePath }

public struct VerifyRow: Sendable, Equatable { public let line: Int, path: String, status: VerifyStatus }

public struct VerifyReport: Sendable, Equatable {
    public let algorithm: ChecksumAlgorithm?
    public let rows: [VerifyRow]
    public let malformed: [Int]
    public func count(_ s: VerifyStatus) -> Int { rows.filter { $0.status == s }.count }
    public var allPassed: Bool { malformed.isEmpty && !rows.isEmpty && rows.allSatisfy { $0.status == .pass } }

    /// Localization keys with counts for the summary line (zero counts left out), e.g. `("checksum.sum.pass.few", 2)`.
    public func summary(locale: Locale) -> [(key: String, count: Int)] {
        let parts: [(String, Int)] = [("checksum.sum.pass", count(.pass)), ("checksum.sum.fail", count(.fail)), ("checksum.sum.missing", count(.missing)),
                                      ("checksum.sum.notDownloaded", count(.notDownloaded)), ("checksum.sum.unsafe", count(.unsafePath)),
                                      ("checksum.sum.malformed", malformed.count)]
        return parts.filter { $0.1 > 0 }.map { (Plural.key($0.0, $0.1, locale: locale), $0.1) }
    }
}

public enum ChecksumVerify {
    public static let maxSumsFileSize: Int64 = 16 << 20

    /// Reads the sums file and checks every listed file inside the sums file's own folder. Paths that are absolute, contain `..`,
    /// or resolve (through symlinks) outside that folder are `.unsafePath` and never read.
    public static func run(_ sums: URL, provider: any DigestProvider = PortableDigestProvider(), reader: any ChunkReader = FileChunkReader(),
                           isPlaceholder: @Sendable (URL) -> Bool = { _ in false }, shouldStop: () -> Bool = { Task.isCancelled },
                           progress: (Int64, Int64) -> Void = { _, _ in }) throws -> VerifyReport {
        let info = try FileInfo.read(sums)
        guard info.kind == .file, info.mark.size <= maxSumsFileSize else { throw CoreError.unsupported(sums.lastPathComponent) }
        // An iCloud placeholder sums file is never read: reading it would download it (ADR 0013).
        guard !isPlaceholder(sums) else { throw CoreError.unsupported(sums.lastPathComponent) }
        let data = try fs(sums.path) { try Data(contentsOf: sums) }
        let parsed = ChecksumFile.parse(String(decoding: data, as: UTF8.self), fileName: sums.lastPathComponent)
        let folder = sums.deletingLastPathComponent().resolvingSymlinksInPath()
        var rows: [VerifyRow] = [], jobs: [(SumsEntry, URL)] = []
        for e in parsed.entries {
            if shouldStop() { throw CancellationError() }
            let url = folder.appendingPathComponent(e.path)
            let real = url.resolvingSymlinksInPath().path
            if e.unsafe || !real.hasPrefix(folder.path.hasSuffix("/") ? folder.path : folder.path + "/") {
                rows.append(VerifyRow(line: e.line, path: e.path, status: .unsafePath)); continue
            }
            var isDir: ObjCBool = false
            guard FileManager().fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                rows.append(VerifyRow(line: e.line, path: e.path, status: .missing)); continue
            }
            jobs.append((e, URL(fileURLWithPath: real)))
        }
        let total = jobs.reduce(Int64(0)) { $0 + ((try? FileInfo.read($1.1).mark.size) ?? 0) }
        var done: Int64 = 0
        progress(0, total)
        if let alg = parsed.algorithm {
            for (e, url) in jobs {
                let status: VerifyStatus
                switch try Checksum.compute(url, algorithm: alg, provider: provider, reader: reader, isPlaceholder: isPlaceholder,
                                            shouldStop: shouldStop, progress: { done += $0; progress(done, total) }) {
                case .notDownloaded: status = .notDownloaded
                case .hex(let h): status = h == e.hex ? .pass : .fail
                }
                rows.append(VerifyRow(line: e.line, path: e.path, status: status))
            }
        }
        return VerifyReport(algorithm: parsed.algorithm, rows: rows.sorted { $0.line < $1.line }, malformed: parsed.malformed)
    }
}

extension Planner {
    /// Saving a sums file: the text goes into a staging folder first, then a normal copy plan (review, queue, journal, undo)
    /// puts it next to the files. A name that is already taken is a conflict, never an overwrite.
    public func publish(checksumText text: String, name: String, into folder: URL, staging: URL) throws(CoreError) -> OperationPlan {
        try Naming.validate(name, existing: [])
        try fs(staging.path) { try FileManager().createDirectory(at: staging, withIntermediateDirectories: true) }
        let staged = staging.appendingPathComponent(name)
        try fs(staged.path) { try Data(text.utf8).write(to: staged) }
        return try copy([staged], into: folder, policy: .stopOnConflict)
    }
}
