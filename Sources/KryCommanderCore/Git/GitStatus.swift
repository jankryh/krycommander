import Foundation

/// What the Git column shows for a name. `Comparable` by priority: conflict wins, ignored is weakest (V15-AC-21, 22).
public enum GitFileState: Int, Sendable, Comparable, CaseIterable {
    case ignored, untracked, added, modified, conflict
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var letter: String { switch self { case .ignored: "!"; case .untracked: "?"; case .added: "A"; case .modified: "M"; case .conflict: "U" } }
    public var localizationKey: String { "git.state.\(self)" }
}

public struct GitHeader: Sendable, Equatable {
    public var oid = "", head = "", upstream: String?, ahead = 0, behind = 0
    public init() {}
    public init(oid: String, head: String, upstream: String? = nil, ahead: Int = 0, behind: Int = 0) {
        self.oid = oid; self.head = head; self.upstream = upstream; self.ahead = ahead; self.behind = behind
    }
}

public struct GitEntry: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case ordinary, renamed, copied, unmerged, untracked, ignored }
    public let kind: Kind
    /// Two letters (`.M`, `A.`, `UU`); `??` and `!!` for the other kinds.
    public let xy: String
    /// Relative to the repository root. A folder git lists as a unit ends with `/`.
    public let path: String
    /// Renames and copies: the path before.
    public let origPath: String?
    public let isSubmodule: Bool

    /// Mapping decided in the plan (open question 12): conflict > added (`A` in X, rename, copy) > any other change = modified.
    public var state: GitFileState {
        switch kind {
        case .untracked: return .untracked
        case .ignored: return .ignored
        case .unmerged: return .conflict
        case .renamed, .copied: return .added
        case .ordinary:
            if xy.contains("U") || xy == "AA" || xy == "DD" { return .conflict }
            return xy.first == "A" ? .added : .modified
        }
    }
}

public struct GitStatus: Sendable, Equatable {
    public var header = GitHeader()
    public var entries: [GitEntry] = []

    /// `git status --porcelain=v2 -z --branch` output. Records end in NUL; a rename or copy is followed by one more record, its original
    /// path. Anything cut short or unknown fails closed (the column stays empty).
    public static func parse(_ output: String) throws(CoreError) -> GitStatus {
        var records = Array(output.utf8).split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if records.last == "" { records.removeLast() }          // the trailing NUL
        var out = GitStatus(), i = 0
        func bad() -> CoreError { .corruptStatus(records.indices.contains(i) ? String(records[i].prefix(80)) : "") }
        while i < records.count {
            let r = records[i]
            i += 1
            if r.hasPrefix("# ") {
                let f = r.dropFirst(2).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
                guard f.count == 2 else { i -= 1; throw bad() }
                switch f[0] {
                case "branch.oid": out.header.oid = String(f[1])
                case "branch.head": out.header.head = String(f[1])
                case "branch.upstream": out.header.upstream = String(f[1])
                case "branch.ab":
                    let ab = f[1].split(separator: " ")
                    guard ab.count == 2, ab[0].hasPrefix("+"), ab[1].hasPrefix("-"),
                          let a = Int(ab[0].dropFirst()), let b = Int(ab[1].dropFirst()) else { i -= 1; throw bad() }
                    out.header.ahead = a; out.header.behind = b
                default: break                               // future headers
                }
                continue
            }
            // type, then the fixed fields, then the path (which may hold spaces)
            let counts: [Character: Int] = ["1": 8, "2": 9, "u": 10]
            guard let t = r.first, r.dropFirst().first == " " || r.count == 1 else { i -= 1; throw bad() }
            switch t {
            case "?", "!":
                guard r.count > 2 else { i -= 1; throw bad() }
                out.entries.append(GitEntry(kind: t == "?" ? .untracked : .ignored, xy: t == "?" ? "??" : "!!", path: String(r.dropFirst(2)), origPath: nil, isSubmodule: false))
            case "1", "2", "u":
                let f = r.split(separator: " ", maxSplits: counts[t]!, omittingEmptySubsequences: false)
                guard f.count == counts[t]! + 1, f[1].count == 2, !f.last!.isEmpty else { i -= 1; throw bad() }
                var orig: String?
                if t == "2" {
                    guard i < records.count, !records[i].isEmpty else { throw bad() }       // the original path is the next record
                    orig = records[i]; i += 1
                }
                let score = t == "2" ? f[8] : ""
                let kind: GitEntry.Kind = t == "1" ? .ordinary : t == "u" ? .unmerged : score.hasPrefix("C") ? .copied : .renamed
                out.entries.append(GitEntry(kind: kind, xy: String(f[1]), path: String(f.last!), origPath: orig, isSubmodule: f[2].hasPrefix("S")))
            default: i -= 1; throw bad()
            }
        }
        return out
    }

    /// States per name of the shown folder. `prefix` is `git rev-parse --show-prefix` (`""` at the root, else `sub/dir/`).
    /// A folder gets the strongest state of its contents; it is ignored only when everything listed in it is.
    public func states(in prefix: String) -> [String: GitFileState] {
        var per: [String: [GitFileState]] = [:]
        for e in entries where e.path.hasPrefix(prefix) && e.path.count > prefix.count && !e.path.split(separator: "/").contains("..") {
            let rest = e.path.dropFirst(prefix.count)
            let name = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? String(rest)
            per[name, default: []].append(e.state)
        }
        return per.mapValues { s in s.filter { $0 != .ignored }.max() ?? .ignored }
    }

    public static func states(in status: GitStatus, prefix: String) -> [String: GitFileState] { status.states(in: prefix) }

    /// `main`, `main ↑2 ↓1`, `(detached) 1a2b3c4`, `main (no commits)`.
    public var branchLabel: String { Self.branchLabel(header) }
    public static func branchLabel(_ h: GitHeader) -> String {
        if h.head == "(detached)" { return "(detached) " + h.oid.prefix(7) }
        var s = h.head
        if h.oid == "(initial)" { return s + " (no commits)" }
        if h.ahead > 0 { s += " ↑\(h.ahead)" }
        if h.behind > 0 { s += " ↓\(h.behind)" }
        return s
    }
}
