import Foundation

/// Text shown in the pane lists and footers (pure, so it is tested on Linux).
public enum Display {
    /// `28 B`, `1.2 KB`, `3.7 MB` — decimal units (as Finder), always a space, one decimal above bytes.
    /// Czech (`cs…` locale) uses a decimal comma; everything else prints as before.
    public static func size(_ bytes: Int64, locale: Locale = Locale(identifier: "en")) -> String {
        guard bytes >= 1000 else { return "\(max(bytes, 0)) B" }
        var v = Double(bytes), i = 0
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        while v >= 999.95 && i < units.count - 1 { v /= 1000; i += 1 }   // 999.95 would print as "1000.0"
        let n = String(format: "%.1f", v)
        return (isCzech(locale) ? n.replacingOccurrences(of: ".", with: ",") : n) + " " + units[i]
    }

    static func isCzech(_ l: Locale) -> Bool { l.identifier.hasPrefix("cs") }

    /// `YYYY-MM-DD HH:MM` in the given zone (local by default); Czech: `24.12.2026 11:20` (owner: dd.mm.yyyy, no spaces).
    /// Fixed formats instead of `DateFormatter`, so Linux and macOS print the same.
    public static func date(_ d: Date, in zone: TimeZone = .current, locale: Locale = Locale(identifier: "en")) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        if isCzech(locale) { return String(format: "%02d.%02d.%04d %02d:%02d", c.day!, c.month!, c.year!, c.hour!, c.minute!) }
        return String(format: "%04d-%02d-%02d %02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
    }

    /// `2026-12-24`; Czech `24.12.2026` (the Created column).
    public static func day(_ d: Date, in zone: TimeZone = .current, locale: Locale = Locale(identifier: "en")) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return isCzech(locale) ? String(format: "%02d.%02d.%04d", c.day!, c.month!, c.year!) : String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// `-rw-r--r--`, `drwxr-xr-x`, `lrwxr-xr-x`; setuid / setgid / sticky show as `s` / `S` / `t` / `T`.
    public static func permissions(_ bits: UInt16, kind: EntryKind) -> String {
        let type = kind == .directory ? "d" : kind == .symlink ? "l" : "-"
        func triple(_ shift: UInt16, special: Bool, on: String, off: String) -> String {
            let r = bits >> shift & 4 != 0 ? "r" : "-", w = bits >> shift & 2 != 0 ? "w" : "-"
            let x = bits >> shift & 1 != 0
            return r + w + (special ? (x ? on : off) : (x ? "x" : "-"))
        }
        return type + triple(6, special: bits & 0o4000 != 0, on: "s", off: "S")
            + triple(3, special: bits & 0o2000 != 0, on: "s", off: "S")
            + triple(0, special: bits & 0o1000 != 0, on: "t", off: "T")
    }

    /// Text after the last dot (`archive.tar.gz` → `gz`); empty for folders, dot-files (`.bashrc`) and names without a dot.
    public static func fileExtension(_ e: Entry) -> String {
        guard e.kind != .directory, let dot = e.name.lastIndex(of: "."), dot != e.name.startIndex else { return "" }
        return String(e.name[e.name.index(after: dot)...])
    }

    /// Type glyph column: `[/]` folder, `[@]` symlink, `[.]` file, `[^]` the `..` row.
    public static func glyph(_ e: Entry) -> String {
        if e.name == PaneState.parentRowName { return "[^]" }
        switch e.kind { case .directory: return "[/]"; case .symlink: return "[@]"; case .file: return "[.]" }
    }
}

extension PaneState {
    /// Entries shown, without the synthetic `..` row.
    public var visibleCount: Int { visible.filter { $0.name != Self.parentRowName }.count }
    /// Total bytes of the marked files (marked folders count 0: their size is not read in the listing).
    public var selectionBytes: Int64 {
        visible.filter { selection.contains($0.name) }.reduce(0) { $0 + ($1.size ?? 0) }
    }
}
