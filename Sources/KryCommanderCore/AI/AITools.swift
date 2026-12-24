import Foundation

/// Run-scoped file IDs (M4-AC-04): every file or folder the tools return gets an ID bound to its `FileMark`.
/// IDs from another run are unknown to this table and therefore rejected.
public final class FileIDTable: @unchecked Sendable {     // all state behind `lock`
    public struct Entry: Sendable, Equatable { public let url: URL, mark: FileMark, isDirectory: Bool }
    public let runID: String
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var byPath: [String: String] = [:]

    public init() { runID = String(UUID().uuidString.prefix(4)).lowercased() }

    public func register(_ url: URL, mark: FileMark, isDirectory: Bool) -> String {
        lock.withLock {
            if let id = byPath[url.path], entries[id]?.mark == mark { return id }
            let id = "\(runID)-\(entries.count + 1)"
            entries[id] = Entry(url: url, mark: mark, isDirectory: isDirectory); byPath[url.path] = id
            return id
        }
    }
    public func lookup(_ id: String) -> Entry? { lock.withLock { entries[id] } }
    public var all: [(id: String, entry: Entry)] { lock.withLock { entries.map { ($0.key, $0.value) } } }
}

/// Approved roots and the credential exclusion list (M4-AC-04). Roots are stored symlink-resolved.
public struct ApprovedRoots: Sendable, Equatable {
    public let roots: [URL]
    public init(_ urls: [URL]) { roots = urls.map { $0.standardizedFileURL.resolvingSymlinksInPath() } }

    /// Real path of `path` when it is absolute, free of `..`, inside a root and not a credential path.
    public func resolve(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.contains("\0"), !path.split(separator: "/").contains("..") else { return nil }
        let real = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        return contains(real) ? real : nil
    }

    public func contains(_ real: URL) -> Bool {
        let p = real.path
        return !Self.isCredential(p) && roots.contains { p == $0.path || p.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
    }
    public func isRoot(_ real: URL) -> Bool { roots.contains { $0.path == real.path } }

    public static func isCredential(_ path: String) -> Bool {
        let comps = path.split(separator: "/").map { $0.lowercased() }
        let dirs: Set<String> = [".ssh", ".gnupg", ".aws", ".kube"]
        for (i, c) in comps.enumerated() {
            if dirs.contains(c) || c.hasPrefix(".env") || c.hasSuffix(".pem") || c.hasSuffix(".key")
                || c.hasPrefix("id_rsa") || c.hasPrefix("id_ed25519") || c.hasPrefix("id_ecdsa") || c.hasPrefix("id_dsa") || c == ".netrc" { return true }
            if c == "library", i + 1 < comps.count, comps[i + 1] == "keychains" { return true }
        }
        return false
    }
}

/// Read-only tools (list_directory, glob, grep, read_file). Never throws: a refusal is a short text for the model.
public final class AIToolbox: @unchecked Sendable {      // table is internally locked; the rest is immutable
    public static let maxResults = 100, maxExamined = 100_000, pageChars = 6_000, maxFileBytes = 32 * 1024 * 1024
    static let grepReadBytes = 1 << 20, grepBudget = 256 << 20, maxArgBytes = 64 * 1024

    public let roots: ApprovedRoots
    public let files: FileIDTable
    private let pdfText: (@Sendable (URL) -> String?)?
    private let examinedCap: Int

    public init(roots: [URL], files: FileIDTable = FileIDTable(), pdfText: (@Sendable (URL) -> String?)? = nil, examinedCap: Int = AIToolbox.maxExamined) {
        self.examinedCap = examinedCap
        self.roots = ApprovedRoots(roots); self.files = files; self.pdfText = pdfText
    }

    public func call(name: String, arguments: String) -> String {
        guard arguments.utf8.count <= Self.maxArgBytes, !jsonNestingExceeds(Data(arguments.utf8), 16),
              let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] else { return "error: bad arguments" }
        switch name {
        case "list_directory": return withDir(args) { listDirectory($0) }
        case "glob": return withDir(args) { glob($0, pattern: args["pattern"] as? String ?? "") }
        case "grep": return withDir(args) { grep($0, text: args["text"] as? String ?? "") }
        case "read_file": return readFile(args["file"] as? String ?? "", page: args["page"] as? Int ?? 1)
        default: return "error: unknown tool"
        }
    }

    private func withDir(_ a: [String: Any], _ body: (URL) -> String) -> String {
        guard let p = a["path"] as? String, let u = roots.resolve(p) else { return "error: path is outside the approved roots or excluded" }
        guard (try? FileInfo.read(u))?.kind == .directory else { return "error: not a folder" }
        return body(u)
    }

    private func line(_ u: URL, _ info: FileInfo) -> String {
        let id = files.register(u, mark: info.mark, isDirectory: info.kind == .directory)
        return "\(id)\t\(info.kind == .directory ? "dir" : "file")\t\(info.kind == .directory ? 0 : info.mark.size)\t\(u.path)"
    }

    /// Direct children, symlinks skipped (an ID must never stand for a link's target), credential paths skipped.
    private func children(_ dir: URL) -> [(URL, FileInfo)] {
        let names = ((try? FileManager().contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        return names.compactMap { n in
            let u = dir.appendingPathComponent(n)
            guard !ApprovedRoots.isCredential(u.path), let i = try? FileInfo.read(u), i.kind != .symlink else { return nil }
            return (u, i)
        }
    }

    func listDirectory(_ dir: URL) -> String {
        let all = children(dir)
        var out = all.prefix(Self.maxResults).map { line($0.0, $0.1) }
        if all.count > Self.maxResults { out.append("(truncated: \(all.count - Self.maxResults) more entries)") }
        return out.isEmpty ? "(empty)" : out.joined(separator: "\n")
    }

    /// Depth-first walk; returns true when the examined-entries cap stopped it.
    private func walk(_ dir: URL, examined: inout Int, _ visit: (URL, FileInfo) -> Bool) -> Bool {
        var stack = [dir]
        while let d = stack.popLast() {
            for (u, i) in children(d) {
                if Task.isCancelled { return true }
                examined += 1
                if examined > examinedCap { return true }
                if !visit(u, i) { return false }
                if i.kind == .directory { stack.append(u) }
            }
        }
        return false
    }

    func glob(_ dir: URL, pattern: String) -> String {
        guard let match = Self.globMatcher(pattern) else { return "error: bad pattern" }
        var hits: [String] = [], examined = 0, more = false
        let capped = walk(dir, examined: &examined) { u, i in
            let rel = String(u.path.dropFirst(dir.path.count + 1))
            let subject = pattern.contains("/") ? rel : u.lastPathComponent
            if match(subject) {
                if hits.count >= Self.maxResults { more = true; return false }
                hits.append(line(u, i))
            }
            return true
        }
        return render(hits, more: more, capped: capped)
    }

    func grep(_ dir: URL, text: String) -> String {
        guard !text.isEmpty else { return "error: empty text" }
        var hits: [String] = [], examined = 0, budget = Self.grepBudget, more = false
        let capped = walk(dir, examined: &examined) { u, i in
            guard i.kind == .file, i.mark.size > 0, i.mark.size <= Int64(Self.maxFileBytes) else { return true }
            guard budget > 0 else { return false }
            guard let h = try? FileHandle(forReadingFrom: u) else { return true }
            defer { try? h.close() }
            let data = (try? h.read(upToCount: Self.grepReadBytes)) ?? Data()
            budget -= data.count
            if case .text(let d) = TextDecoding.decode(data, limit: Self.grepReadBytes), d.text.range(of: text, options: .caseInsensitive) != nil {
                if hits.count >= Self.maxResults { more = true; return false }
                hits.append(line(u, i))
            }
            return true
        }
        return render(hits, more: more, capped: capped || budget <= 0)
    }

    private func render(_ hits: [String], more: Bool, capped: Bool) -> String {
        var out = hits
        if more { out.append("(truncated: more than \(Self.maxResults) results)") }
        if capped { out.append(Task.isCancelled ? "(search stopped: cancelled)" : "(search stopped: examined-entries or read budget reached)") }
        return out.isEmpty ? "(no results)" : out.joined(separator: "\n")
    }

    func readFile(_ ref: String, page: Int) -> String {
        let url: URL
        if let e = files.lookup(ref) {
            guard let u = roots.resolve(e.url.path) else { return "error: path is outside the approved roots or excluded" }
            url = u
        } else if let u = roots.resolve(ref) { url = u } else { return "error: unknown file id or path outside the approved roots" }
        guard let info = try? FileInfo.read(url), info.kind == .file else { return "error: not a file" }
        guard info.mark.size <= Int64(Self.maxFileBytes) else { return "error: file is larger than 32 MiB" }
        let text: String
        if url.pathExtension.lowercased() == "pdf" {
            guard let t = pdfText?(url) else { return "error: no text available for this PDF" }
            text = t
        } else {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  case .text(let d) = TextDecoding.decode(data, limit: Self.maxFileBytes) else { return "error: not a UTF-8 or UTF-16 text file" }
            text = d.text
        }
        let id = files.register(url, mark: info.mark, isDirectory: false)
        let pages = max(1, (text.count + Self.pageChars - 1) / Self.pageChars), p = min(max(page, 1), pages)
        let body = String(text.dropFirst((p - 1) * Self.pageChars).prefix(Self.pageChars))
        return "file \(id) page \(p) of \(pages)\n\(body)"
    }

    /// Linear (O(n·m)) wildcard match, case-insensitive: `*` and `?` stay inside one path segment, `**` crosses folders.
    /// nil = bad pattern (empty or over 200 chars). Never backtracks, so a model-chosen pattern cannot stall a walk.
    static func globMatcher(_ g: String) -> (@Sendable (String) -> Bool)? {
        guard !g.isEmpty, g.count <= 200 else { return nil }
        enum T { case lit(Character), one, star, deep }
        var toks: [T] = [], i = g.startIndex
        while i < g.endIndex {
            let c = g[i]
            if c == "*" {
                let n = g.index(after: i)
                if n < g.endIndex, g[n] == "*" { toks.append(.deep); i = g.index(after: n); continue }
                toks.append(.star)
            } else if c == "?" { toks.append(.one) } else { toks.append(.lit(Character(String(c).lowercased()))) }
            i = g.index(after: i)
        }
        let pattern = toks
        return { subject in
            // A star may match nothing: let its state advance without consuming input.
            func close(_ r: inout [Bool]) {
                for j in 0..<pattern.count where r[j] {
                    switch pattern[j] { case .star, .deep: r[j + 1] = true; default: break }
                }
            }
            var cur = [Bool](repeating: false, count: pattern.count + 1); cur[0] = true; close(&cur)
            for ch in subject {
                let c = Character(String(ch).lowercased())
                var next = [Bool](repeating: false, count: pattern.count + 1)
                for j in 0..<pattern.count where cur[j] {
                    switch pattern[j] {
                    case .lit(let l): if l == c { next[j + 1] = true }
                    case .one: if c != "/" { next[j + 1] = true }
                    case .star: if c != "/" { next[j] = true }
                    case .deep: next[j] = true
                    }
                }
                close(&next); cur = next
            }
            return cur[pattern.count]
        }
    }
}
