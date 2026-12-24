import Foundation

public struct UpdateOffer: Sendable, Equatable {
    public let version: AppVersion
    public let dmg: GitHubRelease.Asset
    public let sig: GitHubRelease.Asset
}

public enum UpdateDecision: Sendable, Equatable {
    case upToDate
    case skipped
    case available(UpdateOffer)
    case refused(UpdateRefusal)
}

public enum UpdateCheck {
    /// Hosts the DMG and signature may be downloaded from (always over https).
    static let hosts: Set<String> = ["github.com", "objects.githubusercontent.com"]

    static func trusted(_ u: URL) -> Bool { u.scheme == "https" && u.host.map(hosts.contains) == true && u.port == nil && u.user == nil }

    /// `current`: running CFBundleShortVersionString. Only a strictly newer, well-formed release is offered.
    public static func decide(current: AppVersion, release: GitHubRelease?, skipped: AppVersion?, manual: Bool) -> UpdateDecision {
        guard let release else { return .upToDate }
        guard let v = AppVersion(release.tag) else { return .refused(.badRelease) }
        guard v > current else { return .upToDate }
        let dmgName = "KryCommander-\(v).dmg"
        guard let dmg = release.assets.first(where: { $0.name == dmgName }) else { return .refused(.missingAsset) }
        guard let sig = release.assets.first(where: { $0.name == dmgName + ".sig" }) else { return .refused(.missingSignature) }
        guard trusted(dmg.url), trusted(sig.url) else { return .refused(.untrustedURL) }
        if !manual, skipped == v { return .skipped }
        return .available(UpdateOffer(version: v, dmg: dmg, sig: sig))
    }
}

public enum UpdateSchedule {
    public static let firstDelay: TimeInterval = 15, interval: TimeInterval = 24 * 3600

    /// When the next automatic check is due (nil = never). A `lastCheck` in the future counts as due.
    public static func nextCheck(enabled: Bool, launchedAt: Date, lastCheck: Date?, now: Date) -> Date? {
        guard enabled else { return nil }
        let first = launchedAt.addingTimeInterval(firstDelay)
        guard let last = lastCheck, last <= now else { return first }
        return max(first, last.addingTimeInterval(interval))
    }
}

/// Persisted in `WorkspaceState.updates`.
public struct UpdaterState: Sendable, Codable, Equatable {
    public var autoCheck = true
    public var skippedVersion: String?
    public var lastCheck: Date?
    public init() {}
}
