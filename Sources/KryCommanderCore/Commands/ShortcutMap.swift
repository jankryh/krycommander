import Foundation

public enum ShortcutCheck: Sendable, Equatable { case ok, conflict(String), reserved, needsModifier }

/// Effective chord of every command: the registry default or the user's override (`""` = no shortcut). ADR 0011.
public struct ShortcutMap: Sendable, Equatable {
    public let registry: [CommandSpec]
    public private(set) var overrides: [String: String]

    public init(registry: [CommandSpec] = CommandRegistry.all, overrides: [String: String] = [:]) {
        self.registry = registry
        let ids = Set(registry.map(\.id))
        // a corrupt entry (unknown command, unparsable chord) is dropped, never fatal
        var clean: [String: String] = [:]
        for (id, text) in overrides where ids.contains(id) {
            if text.isEmpty { clean[id] = "" } else if let c = KeyChord.parse(text) { clean[id] = c.description }
        }
        self.overrides = clean
    }

    public func defaultChord(for id: String) -> KeyChord? { registry.first { $0.id == id }?.shortcut.flatMap(KeyChord.parse) }
    public func chord(for id: String) -> KeyChord? {
        if let o = overrides[id] { return KeyChord.parse(o) }   // "" → nil
        return defaultChord(for: id)
    }
    public func command(for chord: KeyChord) -> String? { registry.first { self.chord(for: $0.id) == chord }?.id }

    public mutating func reset(_ id: String) { overrides[id] = nil }
    public mutating func resetAll() { overrides = [:] }
    /// Unbinds `id`.
    public mutating func clear(_ id: String) { overrides[id] = defaultChord(for: id) == nil ? nil : "" }

    /// macOS owns these chords; a menu item on them never fires or steals the system action.
    public static let reserved: Set<String> = [
        "⌘Q", "⌘H", "⌥⌘H", "⌘M", "⌘⇥", "⌘Space", "⌃Space", "⌘`", "⇧⌘3", "⇧⌘4", "⇧⌘5", "⌥⌘D", "⌥⌘⎋",
        "⌃←", "⌃→", "⌃↑", "⌃↓",
    ]

    public func validate(_ chord: KeyChord, for id: String) -> ShortcutCheck {
        if Self.reserved.contains(chord.description) { return .reserved }
        // plain keys type the filter and move the cursor; F1–F12 alone are free
        if !chord.isFunctionKey && chord.modifiers.isDisjoint(with: [.command, .control]) { return .needsModifier }
        if let other = command(for: chord), other != id { return .conflict(other) }
        return .ok
    }

    /// Applies `chord`. A conflict is applied only with `replacing`, which unbinds the other command.
    @discardableResult
    public mutating func assign(_ chord: KeyChord, to id: String, replacing: Bool = false) -> ShortcutCheck {
        let r = validate(chord, for: id)
        switch r {
        case .ok: break
        case .conflict(let other):
            guard replacing else { return r }
            clear(other)
        default: return r
        }
        overrides[id] = defaultChord(for: id) == chord ? nil : chord.description
        return .ok
    }
}
