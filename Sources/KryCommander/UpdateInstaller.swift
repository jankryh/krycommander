import Foundation
import Security
import CryptoKit
import KryCommanderCore

/// The effects of one update run (network, CryptoKit, hdiutil, codesign, spctl, ditto). Every decision is made by the
/// Core's `UpdatePipeline`; every external program is started with an argument vector, never through a shell.
/// Steps run one after another, so the mutable state needs no lock.
final class UpdateInstaller: UpdateSteps, @unchecked Sendable {
    let offer: UpdateOffer
    let session = URLSession(configuration: .ephemeral)
    let staging: URL
    var dmg: URL { staging.appendingPathComponent("update.dmg") }
    var sigFile: URL { staging.appendingPathComponent("update.dmg.sig") }
    var stagedApp: URL { staging.appendingPathComponent("KryCommander.app") }
    private var mountPoint: URL?

    static let stagingPrefix = "KryCommander-update-"

    init(offer: UpdateOffer) {
        self.offer = offer
        staging = Self.cachesFolder.appendingPathComponent(Self.stagingPrefix + UUID().uuidString)
    }

    static var cachesFolder: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }

    /// Leftovers of an earlier run (the helper cannot remove its own folder).
    static func removeStaleStaging() {
        let fm = FileManager.default
        for u in (try? fm.contentsOfDirectory(at: cachesFolder, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix(stagingPrefix) {
            try? fm.removeItem(at: u)
        }
    }

    // MARK: running app

    static func teamID(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return nil }
        return d[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func facts(of app: URL, teamID: String?) -> BundleFacts? {
        guard let d = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let id = d["CFBundleIdentifier"] as? String, let v = d["CFBundleShortVersionString"] as? String,
              let b = d["CFBundleVersion"] as? String else { return nil }
        return BundleFacts(bundleID: id, shortVersion: v, buildVersion: b, teamID: teamID)
    }

    static var running: BundleFacts {
        facts(of: Bundle.main.bundleURL, teamID: teamID(of: Bundle.main.bundleURL))
            ?? BundleFacts(bundleID: "", shortVersion: "0", buildVersion: "0", teamID: nil)
    }

    static var publicKeyText: String {
        Bundle.main.url(forResource: "update_public_key", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// Why this build cannot install updates (nil = it can). Checked before the dialog offers "Install and Restart".
    static func preflight() -> UpdateRefusal? {
        if case .refuse(let r) = InstallTarget.decide(bundleURL: Bundle.main.bundleURL) { return r }
        if !FileManager.default.isWritableFile(atPath: "/Applications") { return .notWritable }
        if running.teamID == nil { return .noTeamID }
        if UpdateSignature.publicKey(fromText: publicKeyText) == nil { return .noPublicKey }
        return nil
    }

    static var isHomebrewManaged: Bool {
        ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"].contains {
            HomebrewInstall.isManaged(caskroomEntries: (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [])
        }
    }

    // MARK: argv-only processes

    @discardableResult
    static func run(_ exe: String, _ args: [String]) async throws -> Data {
        let (status, out) = try await Task.detached { () throws -> (Int32, Data) in
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, data)
        }.value
        guard status == 0 else { throw CocoaError(.executableLoad) }
        return out
    }

    // MARK: UpdateSteps

    func preconditions() async throws {
        if let r = Self.preflight() { throw r }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func fetch(_ asset: GitHubRelease.Asset, to dest: URL, cap: Int) async throws {
        if let r = DownloadCheck.validate(size: asset.size, expected: asset.size, cap: cap) { throw r }   // refuse absurd sizes up front
        var req = URLRequest(url: asset.url, timeoutInterval: 60)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (tmp, resp) = try await session.download(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateRefusal.download }
        let got = (try FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? -1
        if let r = DownloadCheck.validate(size: got, expected: asset.size, cap: cap) { throw r }
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    func download() async throws {
        try await fetch(offer.sig, to: sigFile, cap: DownloadCheck.sigCap)
        try await fetch(offer.dmg, to: dmg, cap: DownloadCheck.dmgCap)
    }

    /// Ed25519 over the exact DMG bytes, before the image is parsed or mounted.
    func verifySignature() async throws {
        guard let key = UpdateSignature.publicKey(fromText: Self.publicKeyText),
              let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { throw UpdateRefusal.noPublicKey }
        guard let text = try? String(contentsOf: sigFile, encoding: .utf8), let sig = UpdateSignature.signature(from: text),
              let bytes = try? Data(contentsOf: dmg, options: .mappedIfSafe),
              pub.isValidSignature(sig, for: bytes) else { throw UpdateRefusal.badSignature }
    }

    func attach() async throws -> URL {
        let out = try await Self.run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountrandom", staging.path, "-plist", dmg.path])
        guard let plist = try? PropertyListSerialization.propertyList(from: out, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mp = entities.compactMap({ $0["mount-point"] as? String }).first else { throw UpdateRefusal.mount }
        mountPoint = URL(fileURLWithPath: mp)
        return URL(fileURLWithPath: mp)
    }

    /// Exactly one `KryCommander.app` at the volume root and it is a real folder, not a link.
    func readCandidate(mounted: URL) async throws -> BundleFacts {
        let items = try FileManager.default.contentsOfDirectory(at: mounted, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        let apps = items.filter { $0.pathExtension == "app" }
        guard apps.count == 1, apps[0].lastPathComponent == "KryCommander.app",
              let v = try? apps[0].resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              v.isSymbolicLink == false, v.isDirectory == true,
              let f = Self.facts(of: apps[0], teamID: nil) else { throw UpdateRefusal.badShape }
        return f
    }

    func codesignVerify(_ app: URL) async throws { try await Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) }
    func teamID(_ app: URL) async throws -> String? { Self.teamID(of: app) }
    func gatekeeperAssess(_ app: URL) async throws { try await Self.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path]) }

    func stage(from app: URL) async throws -> StagedUpdate {
        try await Self.run("/usr/bin/ditto", [app.path, stagedApp.path])
        return StagedUpdate(appURL: stagedApp)
    }
    func verifyStaged(_ s: StagedUpdate) async throws { try await codesignVerify(s.appURL) }

    func detach() async {
        guard let m = mountPoint else { return }
        mountPoint = nil
        if (try? await Self.run("/usr/bin/hdiutil", ["detach", m.path])) == nil {
            _ = try? await Self.run("/usr/bin/hdiutil", ["detach", "-force", m.path])
        }
    }
    func removeStaging() async { try? FileManager.default.removeItem(at: staging) }

    // MARK: swap

    /// Starts the helper that waits for this process to quit, swaps the app and rolls back on failure. Nothing is escalated;
    /// quarantine attributes are left alone.
    func launchHelper(staged: StagedUpdate) throws {
        let script = staging.appendingPathComponent("helper.sh")
        try UpdateHelperScript.source.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), InstallTarget.path, staged.appURL.path,
                       InstallTarget.path + ".update-backup", "/usr/bin/codesign"]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw UpdateRefusal.helper }
    }
}
