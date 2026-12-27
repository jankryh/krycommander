import Foundation

public enum SortKey: String, Sendable, Codable { case name, date, size, ext, kind, permissions, owner, created }

public struct SortSpec: Sendable, Codable, Equatable {
    public var key: SortKey
    public var ascending: Bool
    public init(key: SortKey, ascending: Bool? = nil) {
        self.key = key
        self.ascending = ascending ?? !(key == .date || key == .size || key == .created)   // date, size and created default to descending
    }
    /// Same key flips direction; a new key starts with its default direction.
    public func toggled(_ key: SortKey) -> SortSpec {
        key == self.key ? SortSpec(key: key, ascending: !ascending) : SortSpec(key: key)
    }
}

/// A listing sorted once, with the folded names the filter reads. `Sendable`: built off the main thread (V16-AC-18).
public struct PreparedListing: Sendable {
    public let entries: [Entry], folded: [String]
    let sort: SortSpec, folderSizes: [String: Int64]
}

extension PaneState {
    /// Folders first (always); then the key; ties by name ascending, then id. Every string key (folded name, extension, kind, owner)
    /// is built once per entry, not once per comparison; the order equals the 1.5 `naturalCompare` order (V16-AC-19).
    /// `kind` gives the Finder kind text of an entry (the app injects it; only the Kind column reads it).
    public static func prepare(_ entries: [Entry], sort spec: SortSpec, folderSizes: [String: Int64] = [:],
                               kind: (Entry) -> String = { _ in "" }) -> PreparedListing {
        let folded = entries.map { FileInfo.fold($0.name) }
        // folded (case and diacritics) keys; only the compared column is built
        let keys: [String]
        switch spec.key {
        case .ext: keys = entries.map { FileInfo.fold(Display.fileExtension($0)) }
        case .kind: keys = entries.map { FileInfo.fold(kind($0)) }
        case .owner: keys = entries.map { FileInfo.fold($0.owner ?? "") }
        default: keys = []
        }
        func natural(_ a: String, _ b: String) -> ComparisonResult { a.compare(b, options: .numeric) }
        let order = entries.indices.sorted { i, j in
            let a = entries[i], b = entries[j]
            let ad = a.kind == .directory, bd = b.kind == .directory
            if ad != bd { return ad }
            func byName() -> Bool? {
                let r = natural(folded[i], folded[j])
                return r == .orderedSame ? nil : r == .orderedAscending
            }
            switch spec.key {
            case .name:
                if let n = byName() { return spec.ascending ? n : !n }
            case .date:
                if a.modified != b.modified { return (a.modified < b.modified) == spec.ascending }
            case .size:
                // Folders use computed sizes (M2-AC-23); unknown counts as 0 so the order stays a strict weak ordering.
                let sa = a.size ?? folderSizes[a.name] ?? 0, sb = b.size ?? folderSizes[b.name] ?? 0
                if sa != sb { return (sa < sb) == spec.ascending }
            case .ext, .kind, .owner:
                let r = natural(keys[i], keys[j])
                if r != .orderedSame { return (r == .orderedAscending) == spec.ascending }
            case .permissions:
                let pa = a.permissions ?? 0, pb = b.permissions ?? 0
                if pa != pb { return (pa < pb) == spec.ascending }
            case .created:
                // a missing creation date sorts last in both directions
                switch (a.created, b.created) {
                case let (x?, y?): if x != y { return (x < y) == spec.ascending }
                case (nil, _?): return false
                case (_?, nil): return true
                case (nil, nil): break
                }
            }
            return byName() ?? (a.id < b.id)
        }
        return PreparedListing(entries: order.map { entries[$0] }, folded: order.map { folded[$0] }, sort: spec, folderSizes: folderSizes)
    }
}

/// Same order as `PaneState.prepare(...).entries`; for callers that only need the sorted array.
public func sorted(_ entries: [Entry], by spec: SortSpec, folderSizes: [String: Int64] = [:],
                   kind: (Entry) -> String = { _ in "" }) -> [Entry] {
    PaneState.prepare(entries, sort: spec, folderSizes: folderSizes, kind: kind).entries
}
