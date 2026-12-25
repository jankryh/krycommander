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

private func naturalCompare(_ a: String, _ b: String) -> ComparisonResult {
    a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric])
}

/// Folders first (always); then the key; ties by name ascending.
/// `kind` gives the Finder kind text of an entry (the app injects it; only the Kind column reads it).
public func sorted(_ entries: [Entry], by spec: SortSpec, folderSizes: [String: Int64] = [:],
                   kind: (Entry) -> String = { _ in "" }) -> [Entry] {
    // Kind is computed once per entry, not once per comparison.
    let kinds: [URL: String] = spec.key == .kind ? Dictionary(entries.map { ($0.url, kind($0)) }, uniquingKeysWith: { a, _ in a }) : [:]
    return entries.sorted { a, b in
        let ad = a.kind == .directory, bd = b.kind == .directory
        if ad != bd { return ad }
        func byName() -> Bool? {
            let r = naturalCompare(a.name, b.name)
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
        case .ext:
            let r = naturalCompare(Display.fileExtension(a), Display.fileExtension(b))
            if r != .orderedSame { return (r == .orderedAscending) == spec.ascending }
        case .kind:
            let r = naturalCompare(kinds[a.url] ?? "", kinds[b.url] ?? "")
            if r != .orderedSame { return (r == .orderedAscending) == spec.ascending }
        case .owner:
            let r = naturalCompare(a.owner ?? "", b.owner ?? "")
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
        return byName() ?? (a.name < b.name)
    }
}
