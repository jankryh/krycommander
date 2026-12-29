import Foundation

public enum AppearanceMode: String, Sendable, Codable, CaseIterable { case system, light, dark }
public enum AccentChoice: String, Sendable, Codable, CaseIterable { case system, blue, green, orange, purple }

public struct TabState: Sendable, Codable, Equatable {
    public var sort: SortSpec
    public var filter: String
    public var history: NavigationHistory
    /// Layout of this tab (1.3). Files saved by 1.2 have no key and open as `.full`.
    public var viewMode: ViewMode = .full
    public var folder: URL { history.current }
    public init(folder: URL, sort: SortSpec = SortSpec(key: .name), filter: String = "") {
        self.sort = sort; self.filter = filter; history = NavigationHistory(start: folder)
    }
    private enum CodingKeys: String, CodingKey { case sort, filter, history, viewMode }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        sort = try c.decode(SortSpec.self, forKey: .sort); filter = try c.decode(String.self, forKey: .filter)
        history = try c.decode(NavigationHistory.self, forKey: .history)
        viewMode = (try? c.decodeIfPresent(ViewMode.self, forKey: .viewMode)) ?? .full
    }
}

/// Optional table columns next to Name, Size and Modified (1.4). One set per pane.
public enum ExtraColumn: String, Sendable, Codable, CaseIterable {
    case ext, kind, permissions, owner, created
    public var sortKey: SortKey {
        switch self { case .ext: .ext; case .kind: .kind; case .permissions: .permissions; case .owner: .owner; case .created: .created }
    }
}

/// Tabs of one pane. The last tab cannot be closed.
public struct PaneTabs: Sendable, Codable, Equatable {
    public internal(set) var tabs: [TabState]
    public private(set) var active: Int
    struct ClosedTab: Sendable, Equatable { let index: Int; let tab: TabState }
    static let closedLimit = 10
    /// Reopen stack; not encoded (1.2 keeps it for the session only).
    private var closed: [ClosedTab] = []
    /// Extra columns shown in this pane, always in `ExtraColumn.allCases` order (1.4). A 1.3 file has none.
    public private(set) var columns: [ExtraColumn] = []
    private enum CodingKeys: String, CodingKey { case tabs, active, columns }
    public init(folder: URL) { tabs = [TabState(folder: folder)]; active = 0 }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        tabs = try c.decode([TabState].self, forKey: .tabs); active = try c.decode(Int.self, forKey: .active)
        let raw = (try? c.decodeIfPresent([Lossy<ExtraColumn>].self, forKey: .columns))?.compactMap(\.value) ?? []
        columns = ExtraColumn.allCases.filter(raw.contains)
    }

    public func shows(_ c: ExtraColumn) -> Bool { columns.contains(c) }
    public mutating func show(_ c: ExtraColumn) { columns = ExtraColumn.allCases.filter { $0 == c || columns.contains($0) } }
    /// Hides `c`; every tab of the pane that was sorted by it falls back to name.
    public mutating func hide(_ c: ExtraColumn) {
        columns.removeAll { $0 == c }
        for i in tabs.indices where tabs[i].sort.key == c.sortKey { tabs[i].sort = SortSpec(key: .name) }
    }
    public func hiding(_ c: ExtraColumn) -> PaneTabs { var p = self; p.hide(c); return p }

    public var current: TabState {
        get { tabs[active] }
        set { tabs[active] = newValue }
    }
    /// Tab titles: folder name; only different folders sharing a name get the parent prefixed (`tmp/x`, `other/x`).
    /// Two tabs on the same folder keep the plain name: a prefix would not tell them apart.
    public var labels: [String] {
        func name(_ u: URL) -> String { u.path == "/" ? "/" : u.lastPathComponent }
        let base = tabs.map { name($0.folder) }
        return tabs.indices.map { i in
            let clash = Set(tabs.indices.filter { base[$0] == base[i] }.map { tabs[$0].folder.standardizedFileURL.path })
            guard clash.count > 1 else { return base[i] }
            let f = tabs[i].folder
            return f.path == "/" ? "/" : name(f.deletingLastPathComponent()) + "/" + base[i]
        }
    }
    /// Cmd+T: new tab at the current folder (own sort, filter and history).
    public mutating func open() {
        var t = TabState(folder: current.folder, sort: current.sort)
        t.filter = ""; t.viewMode = current.viewMode
        tabs.insert(t, at: active + 1); active += 1
    }
    /// Closes any tab (the last one is kept). The active tab stays the same tab unless it is the one closed.
    /// The closed tab and its index go on the reopen stack (session only, newest last, at most 10).
    @discardableResult public mutating func close(at i: Int) -> Bool {
        guard tabs.count > 1, tabs.indices.contains(i) else { return false }
        remember(i)
        tabs.remove(at: i)
        if i < active { active -= 1 } else if i == active { active = min(active, tabs.count - 1) }
        return true
    }
    @discardableResult public mutating func close() -> Bool { close(at: active) }
    /// Closes every tab except `i`, which becomes active. The closest ones are pushed last (reopened first).
    public mutating func closeOthers(keeping i: Int) {
        guard tabs.indices.contains(i), tabs.count > 1 else { return }
        for o in tabs.indices.filter({ $0 != i }).sorted(by: { (abs($0 - i), $0) > (abs($1 - i), $1) }) { remember(o) }
        tabs = [tabs[i]]; active = 0
    }
    /// Copy of tab `i` (folder, history, sort, filter) inserted to its right and activated.
    public mutating func duplicate(at i: Int) {
        guard tabs.indices.contains(i) else { return }
        tabs.insert(tabs[i], at: i + 1); active = i + 1
    }
    /// Reopens the most recently closed tab at its old index (clamped) and activates it.
    @discardableResult public mutating func reopenClosed() -> Bool {
        guard let c = closed.popLast() else { return false }
        let at = min(c.index, tabs.count)
        tabs.insert(c.tab, at: at); active = at
        return true
    }
    public var canReopen: Bool { !closed.isEmpty }
    private mutating func remember(_ i: Int) {
        closed.append(ClosedTab(index: i, tab: tabs[i]))
        if closed.count > Self.closedLimit { closed.removeFirst() }
    }
    public mutating func cycle(_ delta: Int) { active = ((active + delta) % tabs.count + tabs.count) % tabs.count }
    public mutating func select(_ i: Int) { if tabs.indices.contains(i) { active = i } }
}

public struct WorkspaceState: Sendable, Codable, Equatable {
    public var left: PaneTabs, right: PaneTabs
    public var places = Places()
    public var recent = RecentActivity()
    public var mode: AppearanceMode = .dark       // default Dark
    public var accent: AccentChoice = .orange     // default accent orange; .system stays selectable
    public var zoom = ZoomLevel()
    public var renameInline = true
    public var railVisible = true       // discoverable by default (M2 design r3)
    public var railWidth: Double = RailLayout.defaultWidth
    public var railCollapsed: Set<RailSection> = []
    public var updates = UpdaterState()
    /// Last Multi-Rename settings (1.3).
    public var multiRename = MultiRenameSpec()
    /// Recent and saved servers (1.3). No credentials, ever.
    public var network = NetworkState()
    /// Thumbnail edge in points, one value for all tabs (1.3); see `ThumbnailSize`.
    public var thumbnailSize = ThumbnailSize.default
    /// Shortcut overrides by command id (1.4); `""` = unbound. Unknown ids and unparsable chords are dropped on load.
    public var shortcuts: [String: String] = [:]
    /// The user's shell commands (1.4).
    public var userCommands: [UserCommand] = []
    /// Git column on or off (1.5, `/git`); on by default.
    public var gitColumn = true
    /// Name colour rules (1.5, Settings → Colours): ordered, first match wins.
    public var colorRules = ColorRules()
    /// Command line (1.6): typed lines (max 100) and whether the bar is shown.
    public var commandHistory = CommandHistory()
    public var commandLineVisible = true
    /// Button bar (1.7, ADR 0015): items and visibility. A 1.6 file has none and gets the default bar.
    public var buttonBar = ButtonBar.defaults
    /// False only in files saved before seeding existed: places are then seeded once on restore.
    /// A seeded list the user emptied stays empty.
    public private(set) var placesSeeded = true

    /// False in files saved before 1.3: untouched seeded volume entries are dropped once on restore.
    public private(set) var favoritesMigrated = true

    public init(home: URL) {
        left = PaneTabs(folder: home); right = PaneTabs(folder: home)
        places = .defaults(home: home)
    }

    private enum CodingKeys: String, CodingKey { case left, right, places, recent, mode, accent, zoom, renameInline, railVisible, railWidth, railCollapsed, placesSeeded, favoritesMigrated, updates, multiRename, network, thumbnailSize, shortcuts, userCommands, gitColumn, colorRules, commandHistory, commandLineVisible, buttonBar }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        left = try c.decode(PaneTabs.self, forKey: .left); right = try c.decode(PaneTabs.self, forKey: .right)
        places = try c.decode(Places.self, forKey: .places); recent = try c.decode(RecentActivity.self, forKey: .recent)
        mode = try c.decode(AppearanceMode.self, forKey: .mode); accent = try c.decode(AccentChoice.self, forKey: .accent)
        zoom = try c.decode(ZoomLevel.self, forKey: .zoom); renameInline = try c.decode(Bool.self, forKey: .renameInline)
        railVisible = try c.decode(Bool.self, forKey: .railVisible)
        railWidth = RailLayout.clampWidth(try c.decodeIfPresent(Double.self, forKey: .railWidth) ?? RailLayout.defaultWidth)
        railCollapsed = try c.decodeIfPresent(Set<RailSection>.self, forKey: .railCollapsed) ?? []
        placesSeeded = try c.decodeIfPresent(Bool.self, forKey: .placesSeeded) ?? false
        favoritesMigrated = (try? c.decodeIfPresent(Bool.self, forKey: .favoritesMigrated)) ?? false
        updates = try c.decodeIfPresent(UpdaterState.self, forKey: .updates) ?? UpdaterState()
        multiRename = try c.decodeIfPresent(MultiRenameSpec.self, forKey: .multiRename) ?? MultiRenameSpec()
        network = try c.decodeIfPresent(NetworkState.self, forKey: .network) ?? NetworkState()
        thumbnailSize = ThumbnailSize.clamp((try? c.decodeIfPresent(Int.self, forKey: .thumbnailSize)) ?? ThumbnailSize.default)
        gitColumn = (try? c.decodeIfPresent(Bool.self, forKey: .gitColumn)) ?? true
        colorRules = (try? c.decodeIfPresent(ColorRules.self, forKey: .colorRules)) ?? ColorRules()
        commandHistory = (try? c.decodeIfPresent(CommandHistory.self, forKey: .commandHistory)) ?? CommandHistory()
        commandLineVisible = (try? c.decodeIfPresent(Bool.self, forKey: .commandLineVisible)) ?? true
        buttonBar = (try? c.decodeIfPresent(ButtonBar.self, forKey: .buttonBar)) ?? .defaults
        // tolerant: a bad entry is dropped, the rest of the workspace survives
        userCommands = (try? c.decodeIfPresent([Lossy<UserCommand>].self, forKey: .userCommands))?.compactMap(\.value) ?? []
        let raw = (try? c.decodeIfPresent([String: String].self, forKey: .shortcuts)) ?? [:]
        shortcuts = ShortcutMap(registry: CommandRegistry(user: userCommands).commands, overrides: raw).overrides
    }

    /// Deleting a user command drops its binding.
    public mutating func removeUserCommand(id: UUID) {
        userCommands.removeAll { $0.id == id }
        shortcuts["user.\(id.uuidString)"] = nil
        buttonBar.removeCommand("user.\(id.uuidString)")
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return try e.encode(self)
    }

    /// Decodes and replaces every missing tab folder by its nearest existing ancestor, then `home`.
    public static func restore(from data: Data, home: URL,
                               exists: (URL) -> Bool = { var d: ObjCBool = false; return FileManager().fileExists(atPath: $0.path, isDirectory: &d) && d.boolValue }) throws -> WorkspaceState {
        var s = try JSONDecoder().decode(WorkspaceState.self, from: data)
        func fix(_ p: inout PaneTabs) {
            for i in p.tabs.indices {
                // History keeps the surviving entries; the current folder falls back to its nearest ancestor.
                let t = p.tabs[i]
                var h = NavigationHistory(start: t.history.entries.first(where: exists) ?? home)
                for u in t.history.entries.dropFirst() where exists(u) { h.visit(u) }
                h.visit(nearest(t.folder, home: home, exists: exists))
                p.tabs[i].history = h
            }
        }
        fix(&s.left); fix(&s.right)
        if !s.placesSeeded { s.places = .defaults(home: home); s.placesSeeded = true }
        if !s.favoritesMigrated { s.places.dropUntouchedVolumes(); s.favoritesMigrated = true }
        return s
    }

    static func nearest(_ u: URL, home: URL, exists: (URL) -> Bool) -> URL {
        var c = u.standardizedFileURL
        while true {
            if exists(c) { return c }
            if c.path == "/" { return home }
            c = c.deletingLastPathComponent()
        }
    }
}

public enum RailSection: String, Sendable, Codable, CaseIterable { case places, network, volumes, recentFolders, recentFiles }

public enum RailLayout {
    public static let defaultWidth = 180.0, range = 140.0...400.0
    /// Width kept inside 140…400 pt; NaN, infinite or negative → the default.
    public static func clampWidth(_ w: Double) -> Double {
        guard w.isFinite, w >= 0 else { return defaultWidth }
        return min(max(w, range.lowerBound), range.upperBound)
    }
}

/// Decodes one array element without failing the whole array.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from d: any Decoder) throws { value = try? T(from: d) }
}
