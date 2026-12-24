import Foundation

public struct FilterQuery: Sendable, Equatable {
    private let folded: String
    private let isGlob: Bool
    public init(_ text: String) {
        folded = FileInfo.fold(text)
        isGlob = text.contains("*") || text.contains("?")
    }
    public var isEmpty: Bool { folded.isEmpty }

    public func matches(_ name: String) -> Bool {
        if folded.isEmpty { return true }
        let n = FileInfo.fold(name)
        return isGlob ? Self.glob(Array(folded), Array(n)) : n.contains(folded)
    }

    /// Whole-name wildcard match: `*` = any run, `?` = one character.
    private static func glob(_ p: [Character], _ s: [Character]) -> Bool {
        var pi = 0, si = 0, star = -1, mark = 0
        while si < s.count {
            if pi < p.count, p[pi] == "?" || p[pi] == s[si] { pi += 1; si += 1 }
            else if pi < p.count, p[pi] == "*" { star = pi; mark = si; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; si = mark }
            else { return false }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
