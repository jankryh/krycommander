import AppKit
import KryCommanderCore

/// App side of ADR 0013: reads the iCloud facts of an item with URL resource values (Core turns them into a `CloudState`),
/// and runs the two explicit actions. mac_risk: every key and API below is written from memory, never compiled on Linux.
/// Generic fallback if one does not build: `facts` returns `CloudFacts()` (everything reads as a local file) and the actions are removed.
enum Cloud {
    private static let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
                                                    .ubiquitousItemIsUploadingKey, .ubiquitousItemIsUploadedKey]

    nonisolated static func facts(_ url: URL) -> CloudFacts {
        guard let v = try? url.resourceValues(forKeys: keys) else { return CloudFacts() }
        let status: CloudFacts.Status? = v.ubiquitousItemDownloadingStatus.flatMap { s -> CloudFacts.Status? in
            s == .notDownloaded ? .notDownloaded : s == .current ? .current : s == .downloaded ? .downloaded : nil
        }
        return CloudFacts(isUbiquitous: v.isUbiquitousItem == true, status: status, isDownloading: v.ubiquitousItemIsDownloading == true,
                          isUploading: v.ubiquitousItemIsUploading == true, isUploaded: v.ubiquitousItemIsUploaded ?? false)
    }

    nonisolated static func state(_ url: URL) -> CloudState { CloudState.from(facts(url), name: url.lastPathComponent) }

    /// THE guard every reader gets (search, compare, hex, checksums, preview): true = never open this item.
    nonisolated static let isPlaceholder: @Sendable (URL) -> Bool = CloudPlaceholder.isPlaceholder(facts)

    static func badge(_ s: CloudState) -> String {
        switch s { case .notDownloaded: " ☁"; case .downloading: " ⇣"; case .uploading: " ⇡"; default: "" }
    }
    /// Finder-like symbol for the Full and Thumbnails views (the text badge above stays for Brief, where rows are plain text).
    static func symbol(_ s: CloudState, pointSize: CGFloat, color: NSColor = .systemBlue) -> NSImage? {   // outlined cloud like the Finder sidebar, blue on request
        let name: String
        switch s { case .notDownloaded: name = "icloud"; case .downloading: name = "icloud.and.arrow.down"; case .uploading: name = "icloud.and.arrow.up"; default: return nil }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium).applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: label(s))?.withSymbolConfiguration(cfg)
    }
    static func label(_ s: CloudState) -> String? { s == .local ? nil : L("cloud.state." + s.rawValue) }
    static func isTransferring(_ s: CloudState) -> Bool { s == .downloading || s == .uploading }

    /// Download Now / Remove Download for the items whose state allows it, off the main thread; the facts are read again
    /// right before the call, so an item that started uploading meanwhile is never evicted. Not a file operation (ADR 0013): no planner, no journal.
    static func run(_ action: CloudAction, _ urls: [URL], done: @escaping @MainActor ([String]) -> Void) {
        Task.detached {
            var errors: [String] = []
            for u in urls {
                let s = state(u)
                guard action == .download ? s.mayDownload : s.mayEvict else { continue }
                do {
                    if action == .download { try FileManager.default.startDownloadingUbiquitousItem(at: u) }
                    else { try FileManager.default.evictUbiquitousItem(at: u) }
                } catch { errors.append("\(u.lastPathComponent): \(error.localizedDescription)") }
            }
            await done(errors)
        }
    }
}
