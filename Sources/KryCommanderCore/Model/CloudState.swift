import Foundation

/// What the app read from the item's URL resource values (ADR 0013). Core never touches `URLResourceValues`: they do not exist on Linux.
public struct CloudFacts: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case notDownloaded, downloaded, current }
    public var isUbiquitous: Bool
    public var status: Status?
    public var isDownloading: Bool, isUploading: Bool, isUploaded: Bool
    public init(isUbiquitous: Bool = false, status: Status? = nil, isDownloading: Bool = false, isUploading: Bool = false, isUploaded: Bool = false) {   // unknown upload state is not evictable
        self.isUbiquitous = isUbiquitous; self.status = status
        self.isDownloading = isDownloading; self.isUploading = isUploading; self.isUploaded = isUploaded
    }
}

public enum CloudState: String, Sendable, Equatable, CaseIterable {
    case local, downloaded, notDownloaded, downloading, uploading

    /// Not an iCloud item → `local`; evicted → `notDownloaded` (`downloading` while the system fetches it);
    /// local data that is uploading or not yet uploaded → `uploading`; else `downloaded`. A legacy `.name.icloud` stub is evicted.
    public static func from(_ f: CloudFacts, name: String? = nil) -> CloudState {
        let stub = name.map(CloudPlaceholder.isLegacyName) ?? false
        guard f.isUbiquitous || stub else { return .local }
        if stub || (f.status != .current && f.status != .downloaded) { return f.isDownloading ? .downloading : .notDownloaded }
        return f.isUploading || !f.isUploaded ? .uploading : .downloaded
    }

    /// THE predicate for every reader of file contents (listing sizes excepted): preview, thumbnails, content search, compare,
    /// hex, checksums. Reading a placeholder makes the system download it, so it is false for `notDownloaded` and `downloading`.
    public var mayRead: Bool { self != .notDownloaded && self != .downloading }

    /// Remove Download is only safe when everything is in iCloud and nothing is moving.
    public var mayEvict: Bool { self == .downloaded }
    public var mayDownload: Bool { self == .notDownloaded }
}

public enum CloudPlaceholder {
    /// `.name.icloud` (the pre-Sonoma stub of an evicted file).
    public static func isLegacyName(_ name: String) -> Bool { name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > 8 }

    /// The closure the Core readers take: true when the item must not be opened. `facts` is the app's resource-value reader.
    public static func isPlaceholder(_ facts: @escaping @Sendable (URL) -> CloudFacts) -> @Sendable (URL) -> Bool {
        { url in !CloudState.from(facts(url), name: url.lastPathComponent).mayRead }
    }
}

public enum CloudAction: Sendable, Equatable { case download, evict }

public enum CloudActions {
    /// Actions to offer for the targets: one allowed by at least one target (mixed selections apply it to those only).
    public static func available(for states: [CloudState]) -> [CloudAction] {
        var out: [CloudAction] = []
        if states.contains(where: \.mayDownload) { out.append(.download) }
        if states.contains(where: \.mayEvict) { out.append(.evict) }
        return out
    }

    /// The targets an action applies to.
    public static func targets(_ action: CloudAction, in items: [(url: URL, state: CloudState)]) -> [URL] {
        items.filter { action == .download ? $0.state.mayDownload : $0.state.mayEvict }.map(\.url)
    }
}
