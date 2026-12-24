import Foundation

/// Why an update was refused. Every case has a localization key (`update.refused.<case>`).
public enum UpdateRefusal: Error, Sendable, Equatable, CaseIterable {
    case badRelease, missingAsset, missingSignature, untrustedURL
    case notInApplications, notWritable, noTeamID, noPublicKey
    case download, badSize, badSignature
    case mount, badShape, bundleMismatch, notNewer, versionMismatch
    case codesign, teamMismatch, gatekeeper, stage, helper

    public var localizationKey: String { "update.refused.\(self)" }
}

/// What the updater reads from an app bundle (Info.plist and its code signature).
public struct BundleFacts: Sendable, Equatable {
    public var bundleID: String, shortVersion: String, buildVersion: String, teamID: String?
    public init(bundleID: String, shortVersion: String, buildVersion: String, teamID: String?) {
        self.bundleID = bundleID; self.shortVersion = shortVersion; self.buildVersion = buildVersion; self.teamID = teamID
    }
}

public enum UpdateCandidate {
    /// Identity and anti-downgrade: same bundle id, short version >= running, build strictly greater, short version == release tag.
    public static func validateIdentity(running: BundleFacts, candidate: BundleFacts, releaseVersion: AppVersion) -> UpdateRefusal? {
        guard candidate.bundleID == running.bundleID else { return .bundleMismatch }
        guard let rv = AppVersion(running.shortVersion), let cv = AppVersion(candidate.shortVersion),
              let rb = Int(running.buildVersion), let cb = Int(candidate.buildVersion) else { return .notNewer }
        guard cv == releaseVersion else { return .versionMismatch }
        // Both must hold: BUILD_NUMBER grows with every release, so a lower or equal build is a replay.
        guard cv >= rv, cb > rb else { return .notNewer }
        return nil
    }
    /// The running app must be signed and the candidate signed by the same team.
    public static func validateTeam(running: BundleFacts, candidate: BundleFacts) -> UpdateRefusal? {
        guard let t = running.teamID, !t.isEmpty, candidate.teamID == t else { return .teamMismatch }
        return nil
    }
    public static func validate(running: BundleFacts, candidate: BundleFacts, releaseVersion: AppVersion) -> UpdateRefusal? {
        validateIdentity(running: running, candidate: candidate, releaseVersion: releaseVersion)
            ?? validateTeam(running: running, candidate: candidate)
    }
}

public enum UpdateSignature {
    private static func decode(_ text: String, bytes: Int) -> Data? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains("\n"), !t.contains("\r"), let d = Data(base64Encoded: t), d.count == bytes else { return nil }
        return d
    }
    /// Raw 32-byte Ed25519 public key from `update_public_key.txt`; the shipped placeholder gives nil.
    public static func publicKey(fromText t: String) -> Data? { decode(t, bytes: 32) }
    /// Raw 64-byte signature from `<dmg>.sig`.
    public static func signature(from t: String) -> Data? { decode(t, bytes: 64) }
}

public enum DownloadCheck {
    public static let dmgCap = 300 * 1024 * 1024, sigCap = 1024
    /// nil = ok. A partial download (size ≠ asset size), an oversized one or an absurd asset size is refused.
    public static func validate(size: Int, expected: Int, cap: Int) -> UpdateRefusal? {
        size == expected && size > 0 && size <= cap ? nil : .badSize
    }
}

public enum InstallTarget {
    public static let path = "/Applications/KryCommander.app"
    public enum Decision: Sendable, Equatable { case replace, refuse(UpdateRefusal) }
    /// Only the app in /Applications is replaced (not translocated copies, mounted volumes or other folders).
    public static func decide(bundleURL: URL) -> Decision {
        bundleURL.standardizedFileURL.path == path ? .replace : .refuse(.notInApplications)
    }
}

public enum HomebrewInstall {
    /// True when `entries` (names in the Caskroom folder) contain the KryCommander cask.
    public static func isManaged(caskroomEntries entries: [String]) -> Bool { entries.contains("krycommander") }
}
