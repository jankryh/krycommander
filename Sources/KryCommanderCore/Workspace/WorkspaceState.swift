import Foundation

public enum AppearanceMode: String, Sendable, Codable, CaseIterable { case system, light, dark }
public enum AccentChoice: String, Sendable, Codable, CaseIterable { case system, blue, green, orange, purple }

public struct TabState: Sendable, Codable, Equatable {
    public var sort: SortSpec
    public var filter: String
    public var history: NavigationHistory
    public var folder: URL { history.current }
    public init(folder: URL, sort: SortSpec = SortSpec(key: .name), filter: String = "") {
        self.sort = sort; self.filter = filter; history = NavigationHistory(start: folder)
    }
}

/// Tabs of one pane. The last tab cannot be closed.
public struct PaneTabs: Sendable, Codable, Equatable {
    public internal(set) var tabs: [TabState]
    public private(set) var active: Int
    public init(folder: URL) { tabs = [TabState(folder: folder)]; active = 0 }

    public var current: TabState {
        get { tabs[active] }
        set { tabs[active] = newValue }
    }
    /// Tab titles: folder name; duplicates get the parent prefixed (`Users/alice`).
    public var labels: [String] {
        func name(_ u: URL) -> String { u.path == "/" ? "/" : u.lastPathComponent }
        let base = tabs.map { name($0.folder) }
        return tabs.indices.map { i in
            guard base.filter({ $0 == base[i] }).count > 1 else { return base[i] }
            let f = tabs[i].folder
            return f.path == "/" ? "/" : name(f.deletingLastPathComponent()) + "/" + base[i]
        }
    }
    /// Cmd+T: new tab at the current folder (own sort, filter and history).
    public mutating func open() {
        var t = TabState(folder: current.folder, sort: current.sort)
        t.filter = ""
        tabs.insert(t, at: active + 1); active += 1
    }
    @discardableResult public mutating func close() -> Bool {
        guard tabs.count > 1 else { return false }
        tabs.remove(at: active); active = min(active, tabs.count - 1); return true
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
    /// False only in files saved before seeding existed: places are then seeded once on restore.
    /// A seeded list the user emptied stays empty.
    public private(set) var placesSeeded = true

    public init(home: URL, volumes: [URL] = Places.mountedVolumes()) {
        left = PaneTabs(folder: home); right = PaneTabs(folder: home)
        places = .defaults(home: home, volumes: volumes)
    }

    private enum CodingKeys: String, CodingKey { case left, right, places, recent, mode, accent, zoom, renameInline, railVisible, placesSeeded }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        left = try c.decode(PaneTabs.self, forKey: .left); right = try c.decode(PaneTabs.self, forKey: .right)
        places = try c.decode(Places.self, forKey: .places); recent = try c.decode(RecentActivity.self, forKey: .recent)
        mode = try c.decode(AppearanceMode.self, forKey: .mode); accent = try c.decode(AccentChoice.self, forKey: .accent)
        zoom = try c.decode(ZoomLevel.self, forKey: .zoom); renameInline = try c.decode(Bool.self, forKey: .renameInline)
        railVisible = try c.decode(Bool.self, forKey: .railVisible)
        placesSeeded = try c.decodeIfPresent(Bool.self, forKey: .placesSeeded) ?? false
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return try e.encode(self)
    }

    /// Decodes and replaces every missing tab folder by its nearest existing ancestor, then `home`.
    public static func restore(from data: Data, home: URL, volumes: @autoclosure () -> [URL] = Places.mountedVolumes(),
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
        if !s.placesSeeded { s.places = .defaults(home: home, volumes: volumes()); s.placesSeeded = true }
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
