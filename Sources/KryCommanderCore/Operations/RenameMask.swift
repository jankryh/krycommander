import Foundation

/// Values a mask renders for one item (Multi-Rename). `name` is the stem, `ext` has no dot.
public struct RenameContext: Sendable {
    public var name: String, ext: String, parent: String, modified: Date, counter: Int, timeZone: TimeZone
    public init(name: String, ext: String, parent: String, modified: Date, counter: Int, timeZone: TimeZone = .current) {
        self.name = name; self.ext = ext; self.parent = parent; self.modified = modified; self.counter = counter; self.timeZone = timeZone
    }
}

/// A parsed rename mask: `[N]` name, `[N2-5]` / `[N3]` / `[N2-]` characters (1-based, grapheme clusters), `[E]` extension,
/// `[C]` counter (start, step and digits come from the spec), `[P]` parent folder, `[Y][M][D][h][m][s]` modification date,
/// `[[` a literal `[`. Placeholders are case-sensitive; anything else in brackets is a mask error.
public struct RenameMask: Sendable, Equatable {
    enum Token: Sendable, Equatable {
        case literal(String), name(from: Int, to: Int?), ext, counter, parent
        case year, month, day, hour, minute, second
    }
    let tokens: [Token]
    let counterDigits: Int

    public static func parse(_ text: String, counterDigits: Int = 1) throws(CoreError) -> RenameMask {
        let chars = Array(text)
        var tokens: [Token] = [], lit = "", i = 0
        func flush() { if !lit.isEmpty { tokens.append(.literal(lit)); lit = "" } }
        while i < chars.count {
            let c = chars[i]
            guard c == "[" else { lit.append(c); i += 1; continue }
            if i + 1 < chars.count, chars[i + 1] == "[" { lit.append("["); i += 2; continue }
            guard let close = chars[(i + 1)...].firstIndex(of: "]") else { throw .invalidMask("[ @\(i + 1)") }
            let body = String(chars[(i + 1)..<close])
            flush()
            switch body {
            case "E": tokens.append(.ext)
            case "C": tokens.append(.counter)
            case "P": tokens.append(.parent)
            case "Y": tokens.append(.year)
            case "M": tokens.append(.month)
            case "D": tokens.append(.day)
            case "h": tokens.append(.hour)
            case "m": tokens.append(.minute)
            case "s": tokens.append(.second)
            case "N": tokens.append(.name(from: 1, to: nil))
            default:
                guard body.first == "N", let r = range(body.dropFirst()) else { throw .invalidMask("[\(body)] @\(i + 1)") }
                tokens.append(.name(from: r.0, to: r.1))
            }
            i = close + 1
        }
        flush()
        return RenameMask(tokens: tokens, counterDigits: counterDigits)
    }

    /// `3` → (3, 3), `2-5` → (2, 5), `2-` → (2, nil). Positions start at 1.
    private static func range(_ s: Substring) -> (Int, Int?)? {
        let parts = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let a = parts.first, !a.isEmpty, a.allSatisfy(\.isASCII), a.allSatisfy(\.isNumber), let from = Int(a), from >= 1 else { return nil }
        if parts.count == 1 { return (from, from) }
        if parts[1].isEmpty { return (from, nil) }
        guard parts[1].allSatisfy(\.isASCII), parts[1].allSatisfy(\.isNumber), let to = Int(parts[1]) else { return nil }
        return (from, to)
    }

    public var usesCounter: Bool { tokens.contains(.counter) }

    public func render(_ c: RenameContext) throws(CoreError) -> String {
        var out = ""
        var cal = Calendar(identifier: .gregorian); cal.timeZone = c.timeZone
        let parts = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: c.modified)
        func pad(_ v: Int?, _ n: Int) -> String { let s = String(v ?? 0); return String(repeating: "0", count: max(0, n - s.count)) + s }
        for t in tokens {
            switch t {
            case .literal(let s): out += s
            case .name(let from, let to):
                let ch = Array(c.name)
                guard from <= ch.count else { continue }
                let end = min(to ?? ch.count, ch.count)
                if end >= from { out += String(ch[(from - 1)..<end]) }
            case .ext: out += c.ext
            case .parent: out += c.parent
            case .counter:
                guard c.counter >= 0 else { throw .invalidMask("[C] \(c.counter)") }
                out += pad(c.counter, counterDigits)
            case .year: out += pad(parts.year, 4)
            case .month: out += pad(parts.month, 2)
            case .day: out += pad(parts.day, 2)
            case .hour: out += pad(parts.hour, 2)
            case .minute: out += pad(parts.minute, 2)
            case .second: out += pad(parts.second, 2)
            }
        }
        return out
    }
}
