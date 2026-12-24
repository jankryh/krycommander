import Foundation

public enum UpdateFeedError: Error, Sendable, Equatable { case tooLarge, malformed }

/// The part of a GitHub release the updater needs. Decoding only; networking is the app's job.
public struct GitHubRelease: Sendable, Equatable {
    public struct Asset: Sendable, Equatable {
        public let name: String
        public let url: URL
        public let size: Int
        public init(name: String, url: URL, size: Int) { self.name = name; self.url = url; self.size = size }
    }
    public let tag: String
    public let name: String
    public let notes: String
    public let pageURL: URL
    public let assets: [Asset]

    public init(tag: String, name: String, notes: String, pageURL: URL, assets: [Asset]) {
        self.tag = tag; self.name = name; self.notes = notes; self.pageURL = pageURL; self.assets = assets
    }

    public static let maxBytes = 1_048_576

    /// nil for drafts and prereleases. Unknown fields are ignored; anything unusable throws.
    public static func decode(_ data: Data) throws -> GitHubRelease? {
        guard data.count <= maxBytes else { throw UpdateFeedError.tooLarge }
        struct RawAsset: Decodable { let name: String; let browser_download_url: String; let size: Int }
        struct Raw: Decodable {
            let tag_name: String; let name: String?; let body: String?; let html_url: String
            let draft: Bool?; let prerelease: Bool?; let assets: [RawAsset]?
        }
        let raw: Raw
        do { raw = try JSONDecoder().decode(Raw.self, from: data) } catch { throw UpdateFeedError.malformed }
        if raw.draft == true || raw.prerelease == true { return nil }
        guard let page = URL(string: raw.html_url) else { throw UpdateFeedError.malformed }
        let assets = (raw.assets ?? []).compactMap { a in
            URL(string: a.browser_download_url).map { Asset(name: a.name, url: $0, size: a.size) }
        }
        return GitHubRelease(tag: raw.tag_name, name: raw.name ?? raw.tag_name, notes: raw.body ?? "", pageURL: page, assets: assets)
    }
}
