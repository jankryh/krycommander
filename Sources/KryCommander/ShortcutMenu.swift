import AppKit
import KryCommanderCore

/// KeyChord (Core, text) ↔ AppKit key equivalents and key events (ADR 0011).
extension KeyChord {
    private static let special: [String: String] = [
        "↩": "\r", "⇥": "\t", "⌫": "\u{8}", "⎋": "\u{1b}", "Space": " ",
        "←": String(UnicodeScalar(NSLeftArrowFunctionKey)!), "→": String(UnicodeScalar(NSRightArrowFunctionKey)!),
        "↑": String(UnicodeScalar(NSUpArrowFunctionKey)!), "↓": String(UnicodeScalar(NSDownArrowFunctionKey)!),
    ]

    var menuKeyEquivalent: (key: String, mods: NSEvent.ModifierFlags) {
        var m: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { m.insert(.control) }
        if modifiers.contains(.option) { m.insert(.option) }
        if modifiers.contains(.shift) { m.insert(.shift) }
        if modifiers.contains(.command) { m.insert(.command) }
        if let s = Self.special[key] { return (s, m) }
        if isFunctionKey, let n = Int(key.dropFirst()) { return (String(UnicodeScalar(NSF1FunctionKey + n - 1)!), m) }
        return (modifiers.contains(.shift) ? key : key.lowercased(), m)
    }

    private static let keyCodes: [UInt16: String] = [
        36: "↩", 76: "↩", 48: "⇥", 51: "⌫", 53: "⎋", 49: "Space", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    /// The chord a key-down event stands for; nil for a bare modifier or an unknown key.
    init?(event: NSEvent) {
        var m: Modifiers = []
        let f = event.modifierFlags
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.command) { m.insert(.command) }
        if let k = Self.keyCodes[event.keyCode] { self.init(modifiers: m, key: k); return }
        guard let c = event.charactersIgnoringModifiers, c.count == 1, let chord = KeyChord.parse(c) else { return nil }
        self.init(modifiers: m, key: chord.key)
    }
}

extension AppDelegate {
    /// `menu.copy` → `copy`; nil when the registry has no such command.
    static func commandID(forMenu title: String) -> String? {
        guard title.hasPrefix("menu.") else { return nil }
        let raw = String(title.dropFirst(5))
        let id = ["preview": "togglePreview", "editFile": "edit", "folderSizes": "sizes", "rail": "toggleRail", "connect": "connectServer"][raw] ?? raw
        return CommandRegistry.byID(id) == nil ? nil : id
    }
}
