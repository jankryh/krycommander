import Foundation

public struct Place: Sendable, Codable, Equatable, Identifiable {
    public var id: String { url.standardizedFileURL.path }
    public var name: String
    public let url: URL
}

/// Favorites of the side rail (the Codable key stays `places`, so saved files keep working).
public struct Places: Sendable, Codable, Equatable {
    public private(set) var items: [Place] = []
    public init() {}

    /// First-launch list: Home, Desktop, Documents, Downloads, Applications. No volumes (they live in Network / Volumes).
    public static func defaults(home: URL) -> Places {
        var p = Places()
        p.add(home, name: "Home")
        for n in ["Desktop", "Documents", "Downloads"] { p.add(home.appendingPathComponent(n, isDirectory: true)) }
        p.add(URL(fileURLWithPath: "/Applications", isDirectory: true))
        return p
    }

    /// One-time migration: drops untouched seed entries of mounted volumes (under /Volumes, name still the last
    /// path component). A renamed entry is the user's choice and stays.
    public mutating func dropUntouchedVolumes() {
        items.removeAll {
            let c = $0.url.standardizedFileURL.pathComponents
            return c.count == 3 && c[0] == "/" && c[1] == "Volumes" && $0.name == c[2]
        }
    }

    /// The folder a drop or "add" means: a folder itself, a file's parent folder.
    public static func folder(for url: URL, isDirectory: (URL) -> Bool = { var d: ObjCBool = false; return FileManager().fileExists(atPath: $0.path, isDirectory: &d) && d.boolValue }) -> URL {
        isDirectory(url) ? url : url.deletingLastPathComponent()
    }

    /// Deduplicated by standardized path; default name = last path component. `at` clamps to the list.
    @discardableResult
    public mutating func add(_ url: URL, name: String? = nil, at index: Int? = nil) -> Bool {
        let u = url.standardizedFileURL
        guard !items.contains(where: { $0.id == u.path }) else { return false }
        items.insert(Place(name: name ?? (u.path == "/" ? "/" : u.lastPathComponent), url: u), at: min(max(index ?? items.count, 0), items.count))
        return true
    }
    public mutating func rename(_ id: String, to name: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        items[i].name = name
    }
    public mutating func remove(_ id: String) { items.removeAll { $0.id == id } }
    /// Moves `id` to just before `target` (nil = to the end); no-op for unknown ids.
    public mutating func move(_ id: String, before target: String?) {
        guard let from = items.firstIndex(where: { $0.id == id }), target != id else { return }
        let p = items.remove(at: from)
        items.insert(p, at: target.flatMap { t in items.firstIndex { $0.id == t } } ?? items.count)
    }
    public mutating func move(from: Int, to: Int) {
        guard items.indices.contains(from), items.indices.contains(to) else { return }
        items.insert(items.remove(at: from), at: to)
    }
}

public struct RecentItem: Sendable, Equatable { public let url: URL, missing: Bool }

/// Last 50 folders and 50 files, deduplicated, most recent first.
public struct RecentActivity: Sendable, Codable, Equatable {
    public static let limit = 50
    public private(set) var folders: [URL] = [], files: [URL] = []
    public init() {}

    // Resolved, so a link path and its target (e.g. ~/Dropbox and the CloudStorage folder) are one entry.
    public mutating func visitFolder(_ u: URL) { Self.push(u.resolvingSymlinksInPath().standardizedFileURL, &folders) }
    public mutating func touchFile(_ u: URL) { Self.push(u.resolvingSymlinksInPath().standardizedFileURL, &files) }

    private static func push(_ u: URL, _ list: inout [URL]) {
        list.removeAll { $0.path == u.path }; list.insert(u, at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
    }

    /// Missing paths are flagged, not dropped. `exists` is injectable for tests.
    public func items(_ list: [URL], exists: (URL) -> Bool = { FileManager().fileExists(atPath: $0.path) }) -> [RecentItem] {
        list.map { RecentItem(url: $0, missing: !exists($0)) }
    }
}

/// UI zoom: 80–200 % in 10 % steps.
public struct ZoomLevel: Sendable, Codable, Equatable {
    public static let range = 80...200, step = 10
    public private(set) var percent: Int
    public init(percent: Int = 100) {
        let snapped = (percent / Self.step) * Self.step
        self.percent = min(max(snapped, Self.range.lowerBound), Self.range.upperBound)
    }
    public init(from d: any Decoder) throws { self.init(percent: try d.singleValueContainer().decode(Int.self)) }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode(percent) }
    public var scale: Double { Double(percent) / 100 }
    public func zoomedIn() -> ZoomLevel { ZoomLevel(percent: percent + Self.step) }
    public func zoomedOut() -> ZoomLevel { ZoomLevel(percent: percent - Self.step) }
    public static let reset = ZoomLevel()
}
