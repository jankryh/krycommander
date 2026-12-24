import Foundation

public enum TokenKind: String, Sendable, Codable { case keyword, string, comment, number }

public struct SyntaxToken: Sendable, Equatable {
    public let kind: TokenKind
    /// UTF-16 offsets, directly usable as `NSRange` in the app.
    public let range: Range<Int>
}

/// Small hand-written scanner (M3-AC-04): keyword/string/comment/number ranges, never throws, always
/// terminates (unterminated strings end at the line, unterminated block comments at EOF).
/// shortcut: no regex literals, template `${}` nesting or heredocs; upgrade when highlighting looks wrong.
public enum SyntaxTokenizer {
    struct Lang {
        var line: [String] = [], block: (String, String)? = nil
        var quotes: [UInt16] = [0x22], triple = false, hashNeedsSpace = false
        var keywords: Set<String> = []
    }
    static let langs: [String: Lang] = [
        "swift": Lang(line: ["//"], block: ("/*", "*/"), triple: true, keywords: ["func", "let", "var", "if", "else", "guard", "return",
            "struct", "class", "enum", "protocol", "extension", "import", "for", "in", "while", "switch", "case", "default", "public",
            "private", "internal", "static", "init", "self", "nil", "true", "false", "try", "throw", "throws", "async", "await",
            "actor", "some", "any", "do", "catch", "break", "continue", "where", "final", "override", "typealias", "defer"]),
        "python": Lang(line: ["#"], quotes: [0x22, 0x27], triple: true, keywords: ["def", "class", "if", "elif", "else", "for", "while",
            "return", "import", "from", "as", "with", "try", "except", "finally", "raise", "lambda", "pass", "break", "continue",
            "None", "True", "False", "and", "or", "not", "in", "is", "yield", "async", "await", "global", "del"]),
        "javascript": Lang(line: ["//"], block: ("/*", "*/"), quotes: [0x22, 0x27, 0x60], keywords: ["function", "const", "let", "var",
            "if", "else", "for", "while", "return", "import", "export", "from", "class", "extends", "new", "this", "null", "undefined",
            "true", "false", "try", "catch", "finally", "throw", "async", "await", "switch", "case", "default", "break", "continue",
            "typeof", "instanceof", "interface", "type", "enum", "of", "in"]),
        "json": Lang(keywords: ["true", "false", "null"]),
        "yaml": Lang(line: ["#"], quotes: [0x22, 0x27], hashNeedsSpace: true, keywords: ["true", "false", "null", "yes", "no", "on", "off"]),
        "shell": Lang(line: ["#"], quotes: [0x22, 0x27], hashNeedsSpace: true, keywords: ["if", "then", "else", "elif", "fi", "for", "while",
            "do", "done", "case", "esac", "function", "in", "return", "exit", "export", "local", "echo", "set", "unset", "source"]),
    ]

    public static func tokenize(_ text: String, language: String) -> [SyntaxToken] {
        guard let lang = langs[language] else { return [] }
        let s = Array(text.utf16)
        let n = s.count
        let lineP = lang.line.map { Array($0.utf16) }
        let blockP = lang.block.map { (Array($0.0.utf16), Array($0.1.utf16)) }
        var out: [SyntaxToken] = [], i = 0
        func has(_ p: [UInt16], at k: Int) -> Bool { k + p.count <= n && s[k..<(k + p.count)].elementsEqual(p) }
        func isIdent(_ c: UInt16) -> Bool { c == 0x5F || (c >= 0x30 && c <= 0x39) || (c | 0x20 >= 0x61 && c | 0x20 <= 0x7A) }
        func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }
        while i < n {
            let c = s[i]
            // `#` starts a comment in YAML/shell only at a word start (not in `a#b` or `$#`).
            let wordStart = i == 0 || [0x20, 0x09, 0x0A].contains(s[i - 1])
            if lineP.contains(where: { has($0, at: i) }) && (wordStart || !lang.hashNeedsSpace) {
                var j = i; while j < n, s[j] != 0x0A { j += 1 }
                out.append(.init(kind: .comment, range: i..<j)); i = j
            } else if let (open, close) = blockP, has(open, at: i) {
                var j = i + open.count
                while j < n, !has(close, at: j) { j += 1 }
                j = min(n, j + close.count)
                out.append(.init(kind: .comment, range: i..<j)); i = j
            } else if lang.quotes.contains(c) {
                let multi = lang.triple && has([c, c, c], at: i)
                var j = i + (multi ? 3 : 1)
                while j < n {
                    if s[j] == 0x5C { j += 2; continue }                          // backslash escape
                    if multi { if has([c, c, c], at: j) { j += 3; break } }
                    else if s[j] == c { j += 1; break }
                    else if s[j] == 0x0A && c != 0x60 { break }                   // unterminated: stop at the line end
                    j += 1
                }
                j = min(j, n)
                out.append(.init(kind: .string, range: i..<j)); i = j
            } else if isDigit(c) && (i == 0 || !isIdent(s[i - 1])) {
                var j = i; while j < n, isIdent(s[j]) || s[j] == 0x2E { j += 1 }
                out.append(.init(kind: .number, range: i..<j)); i = j
            } else if isIdent(c) {
                var j = i; while j < n, isIdent(s[j]) { j += 1 }
                if lang.keywords.contains(String(decoding: s[i..<j], as: UTF16.self)) { out.append(.init(kind: .keyword, range: i..<j)) }
                i = j
            } else { i += 1 }
        }
        return out
    }
}
