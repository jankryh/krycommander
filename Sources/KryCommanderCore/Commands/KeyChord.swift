import Foundation

/// A keyboard shortcut as text (`⌥⌘F`): modifiers in the fixed order ⌃⌥⇧⌘ plus one key. No AppKit (ADR 0011).
public struct KeyChord: Sendable, Hashable, Codable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1), option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4), command = Modifiers(rawValue: 8)
    }
    public let modifiers: Modifiers
    /// Upper-case letter, digit or punctuation; `F1`…`F12`; or one of `↩ ⇥ ⌫ ⎋ Space ← → ↑ ↓`.
    public let key: String

    public init(modifiers: Modifiers, key: String) { self.modifiers = modifiers; self.key = key }

    private static let named: [String: String] = [
        "return": "↩", "enter": "↩", "↩": "↩", "tab": "⇥", "⇥": "⇥", "esc": "⎋", "escape": "⎋", "⎋": "⎋",
        "space": "Space", "backspace": "⌫", "delete": "⌫", "⌫": "⌫", "←": "←", "→": "→", "↑": "↑", "↓": "↓",
    ]
    private static let marks: [Character: Modifiers] = ["⌃": .control, "^": .control, "⌥": .option, "⇧": .shift, "⌘": .command]

    /// `^⌘T` == `⌃⌘T`; letters are case-insensitive; anything else → nil.
    public static func parse(_ text: String) -> KeyChord? {
        var mods: Modifiers = []
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        while rest.count > 1, let c = rest.first, let m = marks[c] { mods.insert(m); rest = rest.dropFirst() }
        guard !rest.isEmpty else { return nil }
        let low = rest.lowercased()
        if let n = named[low] { return KeyChord(modifiers: mods, key: n) }
        if low.hasPrefix("f"), let n = Int(low.dropFirst()), (1...12).contains(n), String(n) == String(low.dropFirst()) {
            return KeyChord(modifiers: mods, key: "F\(n)")
        }
        guard rest.count == 1, let ch = rest.first, marks[ch] == nil,
              !ch.isWhitespace, !ch.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        let up = String(ch).uppercased()
        return KeyChord(modifiers: mods, key: up.count == 1 ? up : String(ch))
    }

    public var isFunctionKey: Bool { key.count >= 2 && key.hasPrefix("F") }

    public var description: String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "") + key
    }

    public init(from d: any Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        guard let c = Self.parse(s) else { throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: s)) }
        self = c
    }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode(description) }
}
