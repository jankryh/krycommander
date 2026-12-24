import Foundation

/// `1.2.0`, `v1.2.0` or `1.2`. Pre-release suffixes and anything non-numeric are rejected.
public struct AppVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let parts: [Int]   // always 3

    public init?(_ text: String) {
        var s = Substring(text)
        if s.first == "v" { s = s.dropFirst() }
        let raw = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(raw.count) else { return nil }
        var p: [Int] = []
        for r in raw {
            guard !r.isEmpty, r.allSatisfy({ $0 >= "0" && $0 <= "9" }), let n = Int(r) else { return nil }
            p.append(n)
        }
        while p.count < 3 { p.append(0) }
        parts = p
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
    public var description: String { parts.map(String.init).joined(separator: ".") }
}
