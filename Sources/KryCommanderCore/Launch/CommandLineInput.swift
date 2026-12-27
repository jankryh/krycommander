import Foundation

/// What the command line does with the text typed into it (ADR 0014). Pure: no file system, no process.
public enum CommandLineAction: Sendable, Equatable {
    case empty
    case cd(CdTarget)
    case back
    case run(String)
    case refuse(CommandLineRefusal)
}
public enum CdTarget: Sendable, Equatable { case home, path(String) }
public enum CommandLineRefusal: Sendable, Equatable {
    case multiline, cdUnsupported
    public var messageKey: String { self == .multiline ? "cmdline.multiline" : "cmdline.cdUnsupported" }
}

/// Not named `CommandLine`: that is a Swift standard library type.
public enum CommandLineParser {
    /// ⌘↩ (Total Commander's Ctrl+Enter): the text to insert for the cursor item. A plain name stays as is; anything the
    /// shell would treat specially is single-quoted. A trailing space separates it from what is typed next. The user sees
    /// the text before Return, so this is a typing aid, not a safety boundary.
    public static func insertion(name: String) -> String {
        let plain = !name.isEmpty && name.unicodeScalars.allSatisfy { s in
            CharacterSet.alphanumerics.contains(s) || "._-+,@%:/".unicodeScalars.contains(s)
        }
        return (plain ? name : LaunchCommand.shellQuote(name)) + " "
    }

    /// Where the inserted text goes: replaces the selection, a space first when the caret follows a non-space character.
    public static func insert(_ piece: String, into text: String, selection: Range<Int>) -> (text: String, caret: Int) {
        let chars = Array(text), lo = max(0, min(selection.lowerBound, chars.count)), hi = max(lo, min(selection.upperBound, chars.count))
        let lead = lo > 0 && chars[lo - 1] != " " ? " " : ""
        let new = String(chars[..<lo]) + lead + piece + String(chars[hi...])
        return (new, lo + lead.count + piece.count)
    }
    /// `plain` is false for a word the shell would expand: variables, command substitution, globs, braces,
    /// a quoted leading `~`, `#`/`=` first.
    private struct Word { var text = "", plain = true }

    /// POSIX-like word splitting, just enough to decide "is this one plain `cd`".
    /// `operators`: an unquoted `;` `&` `|` `<` `>` `(` `)` was seen. `open`: a quote or backslash never ended.
    private static func tokenize(_ s: String) -> (words: [Word], operators: Bool, open: Bool) {
        var words: [Word] = [], cur = Word(), started = false, ops = false
        func flush() { if started { words.append(cur) }; cur = Word(); started = false }
        func add(_ c: Character, quoted: Bool) {
            if quoted { if cur.text.isEmpty, c == "~" { cur.plain = false } }
            else if "$`*?[{".contains(c) || (cur.text.isEmpty && "#=".contains(c)) { cur.plain = false }
            cur.text.append(c); started = true
        }
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            i = s.index(after: i)
            switch c {
            case " ", "\t": flush()
            case ";", "&", "|", "<", ">", "(", ")": ops = true; flush()
            case "'", "\"":
                started = true
                guard let end = s[i...].firstIndex(of: c) else { return (words, ops, true) }
                let body = s[i..<end]
                if c == "\"", body.contains(where: { "$`\\".contains($0) }) { cur.plain = false }
                for ch in body { add(ch, quoted: true) }
                i = s.index(after: end)
            case "\\":
                guard i < s.endIndex else { return (words, ops, true) }
                add(s[i], quoted: true); i = s.index(after: i)
            default: add(c, quoted: false)
            }
        }
        flush()
        return (words, ops, false)
    }

    public static func parse(_ text: String) -> CommandLineAction {
        if text.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) { return .refuse(.multiline) }
        let t = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if t.isEmpty { return .empty }
        let (words, ops, open) = tokenize(t)
        guard !ops, !open, words.first?.text == "cd" else { return .run(text) }
        if words.count == 1 { return .cd(.home) }
        guard words.count == 2 else { return .refuse(.cdUnsupported) }
        let a = words[1]
        if a.text == "-" { return .back }
        guard a.plain, !a.text.isEmpty, !a.text.hasPrefix("-") else { return .refuse(.cdUnsupported) }
        if a.text.hasPrefix("~"), a.text != "~", !a.text.hasPrefix("~/") { return .refuse(.cdUnsupported) }   // `~user`
        return .cd(.path(a.text))
    }

    /// Lexical, like zsh's logical `cd`: `..` at `/` stays `/`. Never touches the disk.
    public static func resolve(_ t: CdTarget, folder: URL, home: URL) -> URL {
        guard case .path(let p) = t else { return home }
        let full: String
        if p == "~" { full = home.path }
        else if p.hasPrefix("~/") { full = home.path + "/" + p.dropFirst(2) }
        else if p.hasPrefix("/") { full = p }
        else { full = folder.path + "/" + p }
        return URL(fileURLWithPath: full).standardizedFileURL
    }

    /// The typed text goes to zsh byte for byte: no placeholder expansion, a `%` stays a `%` (ADR 0014).
    public static func argv(_ text: String) -> [String] { ["/bin/zsh", "-lc", text] }

    /// Job title: the first 60 characters of the typed text.
    public static func title(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        return t.count > 60 ? String(t.prefix(60)) + "…" : t
    }
}

/// Typed lines, oldest first (workspace.json). Up/Down walk it; the text typed before the first Up comes back after the last Down.
public struct CommandHistory: Sendable, Codable, Equatable {
    public static let limit = 100, maxBytes = 4096
    public private(set) var entries: [String] = []
    private var position: Int?, draft = ""
    public init() {}

    public mutating func record(_ text: String) {
        resetNavigation()
        guard !text.isEmpty, !text.hasPrefix(" "), text.utf8.count <= Self.maxBytes, text != entries.last else { return }
        entries.append(text)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }
    public mutating func older(draft current: String) -> String? {
        guard !entries.isEmpty else { return nil }
        if let p = position { guard p > 0 else { return nil }; position = p - 1 }
        else { draft = current; position = entries.count - 1 }
        return entries[position!]
    }
    public mutating func newer() -> String? {
        guard let p = position else { return nil }
        if p < entries.count - 1 { position = p + 1; return entries[p + 1] }
        position = nil
        return draft
    }
    public mutating func resetNavigation() { position = nil; draft = "" }

    // Navigation state is neither persisted nor part of equality.
    public static func == (a: Self, b: Self) -> Bool { a.entries == b.entries }
    public init(from d: any Decoder) throws {
        let raw = try d.singleValueContainer().decode([Lossy<String>].self)
        entries = Array(raw.compactMap(\.value).suffix(Self.limit))
    }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode(entries) }
}
