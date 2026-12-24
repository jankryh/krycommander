import Foundation

public enum SortKey: String, Sendable, Codable { case name, date, size }

public struct SortSpec: Sendable, Codable, Equatable {
    public var key: SortKey
    public var ascending: Bool
    public init(key: SortKey, ascending: Bool? = nil) {
        self.key = key
        self.ascending = ascending ?? (key == .name)   // date and size default to descending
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
public func sorted(_ entries: [Entry], by spec: SortSpec, folderSizes: [String: Int64] = [:]) -> [Entry] {
    entries.sorted { a, b in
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
        }
        return byName() ?? (a.name < b.name)
    }
}
