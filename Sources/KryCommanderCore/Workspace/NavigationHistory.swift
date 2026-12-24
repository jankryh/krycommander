import Foundation

/// Back/forward list of one tab (current entry = `entries[index]`).
public struct NavigationHistory: Sendable, Codable, Equatable {
    public static let capacity = 100
    public private(set) var entries: [URL]
    public private(set) var index: Int

    public init(start: URL) { entries = [start]; index = 0 }

    public var current: URL { entries[index] }

    /// Pushes a folder and clears the forward part; visiting the current folder again is a no-op.
    public mutating func visit(_ url: URL) {
        guard url != current else { return }
        entries.removeSubrange((index + 1)...)
        entries.append(url)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        index = entries.count - 1
    }

    public mutating func back() -> URL? {
        guard index > 0 else { return nil }
        index -= 1; return entries[index]
    }

    public mutating func forward() -> URL? {
        guard index < entries.count - 1 else { return nil }
        index += 1; return entries[index]
    }
}
