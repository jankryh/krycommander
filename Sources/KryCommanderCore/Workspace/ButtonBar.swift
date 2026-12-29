import Foundation

public enum OpenKind: String, Sendable, Codable { case app, file, folder }

public enum ButtonBarAction: Sendable, Codable, Equatable {
    /// Any `CommandRegistry` id, including `user.<uuid>` (ADR 0012, ADR 0015).
    case command(String)
    /// An absolute local path to open: an app (with the active pane's targets), a file, or a folder (the pane goes there).
    case open(path: String, kind: OpenKind)
}

public struct ButtonBarItem: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var symbol: String, label: String
    public var action: ButtonBarAction
    public init(id: UUID = UUID(), symbol: String, label: String = "", action: ButtonBarAction) {
        self.id = id; self.symbol = symbol; self.label = label; self.action = action
    }
}

/// The button bar (1.7, ADR 0015): a model with pure edits. No AppKit, no execution, no file system.
public struct ButtonBar: Sendable, Codable, Equatable {
    public static let maxItems = 40, maxLabel = 24, maxSymbol = 64
    public static let fallbackSymbol = "questionmark.square"

    public var items: [ButtonBarItem]
    public var visible: Bool
    public init(items: [ButtonBarItem], visible: Bool = true) { self.items = items; self.visible = visible }

    private static func defaultItem(_ n: Int, _ id: String, _ symbol: String) -> ButtonBarItem {
        ButtonBarItem(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!, symbol: symbol, action: .command(id))
    }
    /// Icon only; the tooltip is the command title.
    public static let defaults = ButtonBar(items: [
        defaultItem(1, "refresh", "arrow.clockwise"), defaultItem(2, "sync", "rectangle.split.2x1"),
        defaultItem(3, "sizes", "chart.bar.doc.horizontal"), defaultItem(4, "openTerminal", "terminal"),
        defaultItem(5, "search", "magnifyingglass")])

    public static let curatedSymbols = [
        "arrow.clockwise", "rectangle.split.2x1", "chart.bar.doc.horizontal", "terminal", "magnifyingglass",
        "doc.on.doc", "folder", "folder.badge.plus", "trash", "pencil", "app", "doc", "square.and.arrow.up", "archivebox",
        "eye", "gearshape", "star", "house", "externaldrive", "network", "hammer", "bolt", "text.cursor", "list.bullet"]

    // MARK: edits

    /// `index == nil` appends. Ignored once the bar holds `maxItems`.
    public mutating func add(_ i: ButtonBarItem, at index: Int? = nil) {
        guard items.count < Self.maxItems else { return }
        items.insert(i, at: min(max(index ?? items.count, 0), items.count))
    }
    public mutating func remove(id: UUID) { items.removeAll { $0.id == id } }
    /// SwiftUI `onMove` semantics: `toOffset` is an index in the array before the move.
    public mutating func move(fromOffsets: IndexSet, toOffset: Int) {
        let from = fromOffsets.filter { items.indices.contains($0) }
        let moving = from.map { items[$0] }
        let dest = min(max(toOffset, 0), items.count) - from.filter { $0 < toOffset }.count
        for i in from.reversed() { items.remove(at: i) }
        items.insert(contentsOf: moving, at: min(max(dest, 0), items.count))
    }
    public mutating func update(_ i: ButtonBarItem) {
        if let k = items.firstIndex(where: { $0.id == i.id }) { items[k] = i }
    }
    /// A deleted user command takes its buttons with it.
    public mutating func removeCommand(_ id: String) { items.removeAll { $0.action == .command(id) } }

    // MARK: validation and mapping

    /// Trims; label ≤ 24 characters; symbol ASCII only, ≤ 64 (empty → fallback); an `open` path must be absolute.
    public static func sanitized(_ i: ButtonBarItem) -> ButtonBarItem? {
        var o = i
        o.label = String(i.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLabel))
        let sym = String(i.symbol.unicodeScalars.filter { $0.isASCII && !$0.properties.isWhitespace }.prefix(maxSymbol))
        o.symbol = sym.isEmpty ? fallbackSymbol : sym
        if case .open(let p, let k) = i.action {
            let path = p.trimmingCharacters(in: .whitespacesAndNewlines)
            guard path.hasPrefix("/") else { return nil }
            o.action = .open(path: path, kind: k)
        }
        return o
    }

    /// A button for a dropped file URL. The app decides `kind` off the main thread (package that is no app = file).
    public static func item(forDropped url: URL, kind: OpenKind) -> ButtonBarItem? {
        guard url.isFileURL else { return nil }
        let name = kind == .app ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        let symbol = [OpenKind.app: "app", .file: "doc", .folder: "folder"][kind]!
        return sanitized(ButtonBarItem(symbol: symbol, label: name, action: .open(path: url.path, kind: kind)))
    }

    /// What an `open` button hands to the system: the pane's targets for an app (a local pane only), the file itself,
    /// nothing for a folder (the pane navigates). URLs, never shell text (ADR 0015).
    public static func openURLs(_ kind: OpenKind, path: String, targets: [URL], paneIsLocal: Bool) -> [URL] {
        switch kind {
        case .app: paneIsLocal ? targets : []
        case .file: [URL(fileURLWithPath: path)]
        case .folder: []
        }
    }

    // MARK: coding

    private enum CodingKeys: String, CodingKey { case items, visible }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([Lossy<ButtonBarItem>].self, forKey: .items)) ?? nil
        items = raw.map { Array($0.compactMap { $0.value.flatMap(Self.sanitized) }.prefix(Self.maxItems)) } ?? Self.defaults.items
        visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? true
    }
}
