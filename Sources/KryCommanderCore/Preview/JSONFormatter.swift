import Foundation

public enum JSONFormat: Sendable, Equatable { case pretty(String), invalid(offset: Int)
    /// Valid JSON whose indented form would exceed the output budget: show it raw (not an error).
    case unformatted
}

/// Order-preserving JSON re-indenter (M3-AC-02). Validates strictly (RFC 8259) and copies every
/// string and number token verbatim (shortcut: lone \uD800-\uDFFF escapes are accepted as RFC 8259 allows; JSONSerialization rejects them), so nothing is re-encoded.
public enum JSONFormatter {
    public static func pretty(_ text: String) -> JSONFormat {
        var p = Parser(b: Array(text.utf8))
        do throws(Fail) {
            p.ws(); try p.value(); p.ws()
            guard p.i == p.b.count else { throw Fail(offset: p.i) }
            return p.overflow ? .unformatted : .pretty(String(decoding: p.out, as: UTF8.self))
        } catch { return .invalid(offset: error.offset) }
    }

    struct Fail: Error { let offset: Int }

    private struct Parser {
        let b: [UInt8]; var i = 0; var out: [UInt8] = []; var overflow = false
        static let maxIndent = 32, budget = 1 << 20
        init(b: [UInt8]) { self.b = b }

        mutating func ws() { while i < b.count, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D { i += 1 } }
        /// Newline + indent, capped at `maxIndent` levels. Past the output budget we keep validating
        /// but drop the output, so memory stays bounded however deep or long the input is.
        mutating func nl(_ n: Int) {
            if overflow { return }
            out.append(0x0A); out += repeatElement(0x20, count: min(n, Self.maxIndent) * 2)
            if out.count > Self.budget { overflow = true; out = [] }
        }

        /// Iterative (explicit stack): nesting depth is limited by memory, not by the thread stack.
        mutating func value() throws(Fail) {
            var stack: [(close: UInt8, keyed: Bool)] = []
            while true {
                guard i < b.count else { throw Fail(offset: i) }
                switch b[i] {
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    let keyed = b[i] == UInt8(ascii: "{"), close = keyed ? UInt8(ascii: "}") : UInt8(ascii: "]")
                    out.append(b[i]); i += 1; ws()
                    if i < b.count, b[i] == close { out.append(close); i += 1 } else {
                        stack.append((close, keyed)); try entry(keyed: keyed, depth: stack.count); continue
                    }
                case UInt8(ascii: "\""): try string()
                case UInt8(ascii: "t"): try literal("true")
                case UInt8(ascii: "f"): try literal("false")
                case UInt8(ascii: "n"): try literal("null")
                default: try number()
                }
                // A value is complete: take a separator, or close containers until one continues.
                while let top = stack.last {
                    ws()
                    guard i < b.count else { throw Fail(offset: i) }
                    if b[i] == UInt8(ascii: ",") {
                        out.append(b[i]); i += 1; ws(); try entry(keyed: top.keyed, depth: stack.count); break
                    }
                    guard b[i] == top.close else { throw Fail(offset: i) }
                    i += 1; stack.removeLast(); nl(stack.count); if !overflow { out.append(top.close) }
                }
                if stack.isEmpty { return }
            }
        }

        /// Start of a container member: indent, and for objects the key and colon.
        mutating func entry(keyed: Bool, depth: Int) throws(Fail) {
            nl(depth)
            guard keyed else { return }
            guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw Fail(offset: i) }
            try string(); ws()
            guard i < b.count, b[i] == UInt8(ascii: ":") else { throw Fail(offset: i) }
            i += 1; out += [UInt8(ascii: ":"), 0x20]; ws()
        }

        mutating func string() throws(Fail) {
            let start = i; i += 1
            while i < b.count {
                let c = b[i]
                if c == UInt8(ascii: "\"") { i += 1; out += b[start..<i]; return }
                if c < 0x20 { throw Fail(offset: i) }
                if c == UInt8(ascii: "\\") {
                    guard i + 1 < b.count else { throw Fail(offset: i) }
                    let e = b[i + 1]
                    if e == UInt8(ascii: "u") {
                        guard i + 5 < b.count, b[(i + 2)...(i + 5)].allSatisfy({ $0.isHex }) else { throw Fail(offset: i) }
                        i += 6
                    } else {
                        guard "\"\\/bfnrt".utf8.contains(e) else { throw Fail(offset: i) }
                        i += 2
                    }
                } else { i += 1 }
            }
            throw Fail(offset: i)
        }

        mutating func literal(_ w: StaticString) throws(Fail) {
            let n = w.utf8CodeUnitCount
            guard i + n <= b.count, Array(b[i..<(i + n)]) == Array(UnsafeBufferPointer(start: w.utf8Start, count: n)) else { throw Fail(offset: i) }
            out += b[i..<(i + n)]; i += n
        }

        mutating func number() throws(Fail) {
            let start = i
            func digits() -> Bool { let s = i; while i < b.count, b[i].isDigit { i += 1 }; return i > s }
            if i < b.count, b[i] == UInt8(ascii: "-") { i += 1 }
            guard i < b.count, b[i].isDigit else { throw Fail(offset: i) }
            if b[i] == UInt8(ascii: "0") { i += 1 } else { _ = digits() }
            if i < b.count, b[i] == UInt8(ascii: ".") { i += 1; guard digits() else { throw Fail(offset: i) } }
            if i < b.count, b[i] == UInt8(ascii: "e") || b[i] == UInt8(ascii: "E") {
                i += 1
                if i < b.count, b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-") { i += 1 }
                guard digits() else { throw Fail(offset: i) }
            }
            out += b[start..<i]
        }
    }
}

private extension UInt8 {
    var isDigit: Bool { self >= 0x30 && self <= 0x39 }
    var isHex: Bool { isDigit || (self | 0x20 >= 0x61 && self | 0x20 <= 0x66) }
}
