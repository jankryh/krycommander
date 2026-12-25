import Foundation

/// One colour rule: `;`-separated globs (the same matcher as the filter), what it applies to, a `#RRGGBB` text colour.
public struct ColorRule: Sendable, Codable, Equatable {
    public enum Target: String, Sendable, Codable, CaseIterable { case files, folders, both }
    public var patterns: String
    public var target: Target
    public var hex: String

    public init(patterns: String, target: Target = .both, hex: String) { self.patterns = patterns; self.target = target; self.hex = hex }

    /// `#RRGGBB` only (`#abc` and names are refused).
    public static func isValidHex(_ s: String) -> Bool {
        s.count == 7 && s.first == "#" && s.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit }
    }
    /// 0...255 components, nil when the text is not `#RRGGBB`.
    public var rgb: (r: Int, g: Int, b: Int)? {
        guard Self.isValidHex(hex), let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        return (v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF)
    }
    public var isValid: Bool { Self.isValidHex(hex) && Glob.anyOf(patterns) != nil }
}

/// Ordered rules, first match wins. Invalid rules are dropped when decoding and at most `limit` are kept.
public struct ColorRules: Sendable, Equatable, Codable {
    public static let limit = 50
    public private(set) var rules: [ColorRule]
    private var matchers: [(@Sendable (String) -> Bool)?]

    public init(_ rules: [ColorRule] = []) {
        let kept = Array(rules.filter(\.isValid).prefix(Self.limit))
        self.rules = kept; matchers = kept.map { Glob.anyOf($0.patterns) }
    }
    public init(from d: any Decoder) throws {
        let raw = (try? d.singleValueContainer().decode([Lossy<ColorRule>].self))?.compactMap(\.value) ?? []
        self.init(raw)
    }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode(rules) }
    public static func == (a: Self, b: Self) -> Bool { a.rules == b.rules }

    public var isEmpty: Bool { rules.isEmpty }

    /// The first rule that applies to this name (folders only match `folders` / `both` rules, files `files` / `both`).
    public func match(name: String, isDirectory: Bool) -> ColorRule? {
        for (r, m) in zip(rules, matchers) {
            guard r.target == .both || (r.target == .folders) == isDirectory, let m, m(name) else { continue }
            return r
        }
        return nil
    }
}
