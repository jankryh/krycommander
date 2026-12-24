import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct UpdateLogicTests {
    static func release(tag: String = "v1.2.0", assets: [String]? = nil, host: String = "github.com", scheme: String = "https") -> GitHubRelease {
        let names = assets ?? ["KryCommander-1.2.0.dmg", "KryCommander-1.2.0.dmg.sig"]
        return GitHubRelease(tag: tag, name: tag, notes: "", pageURL: URL(string: "https://github.com/x")!,
                             assets: names.map { .init(name: $0, url: URL(string: "\(scheme)://\(host)/d/\($0)")!, size: 10) })
    }
    static let cur = AppVersion("1.1.0")!

    @Test("V12-AC-32 AppVersion parsing and ordering")
    func version() {
        #expect(AppVersion("1.2.0") == AppVersion("v1.2.0"))
        #expect(AppVersion("1.2") == AppVersion("1.2.0"))
        #expect(AppVersion("1.10.0")! > AppVersion("1.9.0")!)
        #expect(AppVersion("2")! > AppVersion("1.99.99")!)
        for bad in ["", "1.x", "1.2.0-beta", "v", "1..2", "1.2.3.4", "-1.0", "١.٢"] { #expect(AppVersion(bad) == nil, "\(bad)") }
    }

    @Test("V12-AC-33 release fixture decodes; drafts and prereleases are ignored; junk throws")
    func decode() throws {
        let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/update/release.json")
        let data = try Data(contentsOf: u)
        let r = try #require(try GitHubRelease.decode(data))
        #expect(r.tag == "v1.2.0" && r.name == "KryCommander 1.2.0" && r.notes.hasPrefix("Notes line 1"))
        #expect(r.pageURL.absoluteString.hasSuffix("/tag/v1.2.0"))
        #expect(r.assets.map(\.name) == ["KryCommander-1.2.0.dmg", "KryCommander-1.2.0.dmg.sig"] && r.assets[0].size == 5_242_880)
        let text = String(decoding: data, as: UTF8.self)
        for flag in ["\"draft\": true", "\"prerelease\": true"] {
            let key = flag.hasPrefix("\"draft") ? "\"draft\": false" : "\"prerelease\": false"
            #expect(try GitHubRelease.decode(Data(text.replacingOccurrences(of: key, with: flag).utf8)) == nil)
        }
        #expect(throws: UpdateFeedError.malformed) { try GitHubRelease.decode(Data("{nope".utf8)) }
        #expect(throws: UpdateFeedError.malformed) { try GitHubRelease.decode(Data("{}".utf8)) }
        #expect(throws: UpdateFeedError.tooLarge) { try GitHubRelease.decode(Data(count: GitHubRelease.maxBytes + 1)) }
        // boundary: exactly maxBytes passes the size check (zeros are then malformed, not tooLarge)
        #expect(throws: UpdateFeedError.malformed) { try GitHubRelease.decode(Data(count: GitHubRelease.maxBytes)) }
    }

    @Test("V12-AC-34/40 trusted refuses an explicit port, even on a trusted host")
    func trustedPort() {
        for u in ["https://github.com:8443/d/a.dmg", "https://objects.githubusercontent.com:444/d/a.dmg", "https://github.com:443/d/a.dmg"] {
            #expect(!UpdateCheck.trusted(URL(string: u)!), "\(u)")
        }
        #expect(UpdateCheck.trusted(URL(string: "https://github.com/d/a.dmg")!))
    }

    @Test("V12-AC-34 decide: newer only, exact assets, trusted hosts, skip, missing sig")
    func decide() throws {
        func d(_ r: GitHubRelease?, skipped: AppVersion? = nil, manual: Bool = false, current: AppVersion = UpdateLogicTests.cur) -> UpdateDecision {
            UpdateCheck.decide(current: current, release: r, skipped: skipped, manual: manual)
        }
        guard case .available(let o) = d(Self.release()) else { Issue.record("expected available"); return }
        #expect(o.version == AppVersion("1.2.0") && o.dmg.name == "KryCommander-1.2.0.dmg" && o.sig.name.hasSuffix(".dmg.sig"))
        #expect(d(nil) == .upToDate)
        #expect(d(Self.release(), current: AppVersion("1.2.0")!) == .upToDate)     // equal
        #expect(d(Self.release(), current: AppVersion("1.3.0")!) == .upToDate)     // older release
        #expect(d(Self.release(tag: "nonsense")) == .refused(.badRelease))
        #expect(d(Self.release(assets: ["KryCommander-1.2.0.dmg"])) == .refused(.missingSignature))
        #expect(d(Self.release(assets: ["KryCommander-1.2.0.dmg.sig"])) == .refused(.missingAsset))
        #expect(d(Self.release(assets: ["KryCommander-1.1.9.dmg", "KryCommander-1.1.9.dmg.sig"])) == .refused(.missingAsset))
        #expect(d(Self.release(host: "evil.example")) == .refused(.untrustedURL))
        #expect(d(Self.release(host: "github.com.evil.example")) == .refused(.untrustedURL))
        #expect(d(Self.release(host: "github.com", scheme: "http")) == .refused(.untrustedURL))
        #expect(d(Self.release(host: "objects.githubusercontent.com")) != .refused(.untrustedURL))
        #expect(d(Self.release(), skipped: AppVersion("1.2.0")) == .skipped)
        guard case .available = d(Self.release(), skipped: AppVersion("1.2.0"), manual: true) else { Issue.record("manual ignores skip"); return }
        guard case .available = d(Self.release(), skipped: AppVersion("1.1.5")) else { Issue.record("older skip must not hide newer"); return }
    }

    @Test("V12-AC-34 hidden feed override: https or loopback http only; test feed allows loopback assets")
    func feedOverride() {
        #expect(UpdateCheck.feed(override: nil) == (UpdateCheck.feedURL, false))
        #expect(UpdateCheck.feed(override: "https://example.org/r.json").isTest)
        #expect(UpdateCheck.feed(override: "http://127.0.0.1:8000/r.json").url.port == 8000)
        for bad in ["http://example.org/r.json", "http://127.0.0.1.evil.example/r", "file:///etc/passwd", "ftp://127.0.0.1/x", "", "https://"] {
            #expect(UpdateCheck.feed(override: bad) == (UpdateCheck.feedURL, false), "\(bad)")
        }
        let local = Self.release(host: "127.0.0.1", scheme: "http")
        #expect(UpdateCheck.decide(current: Self.cur, release: local, skipped: nil, manual: false) == .refused(.untrustedURL))
        guard case .available = UpdateCheck.decide(current: Self.cur, release: local, skipped: nil, manual: false, testFeed: true) else {
            Issue.record("test feed should allow loopback"); return
        }
        #expect(UpdateCheck.decide(current: Self.cur, release: Self.release(host: "evil.example"), skipped: nil, manual: false, testFeed: true) == .refused(.untrustedURL))
    }

    @Test("V12-AC-35 schedule")
    func schedule() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func n(_ en: Bool = true, last: Date? = nil, now: Date = t0) -> Date? {
            UpdateSchedule.nextCheck(enabled: en, launchedAt: t0, lastCheck: last, now: now)
        }
        #expect(n(false) == nil)
        #expect(n() == t0.addingTimeInterval(15))
        #expect(n(last: t0.addingTimeInterval(-3600)) == t0.addingTimeInterval(86_400 - 3600))     // 23 h left
        #expect(n(last: t0.addingTimeInterval(-86_400 + 5)) == t0.addingTimeInterval(15))          // due sooner, but not before launch + 15 s
        #expect(n(last: t0.addingTimeInterval(100), now: t0.addingTimeInterval(200)) == t0.addingTimeInterval(100 + 86_400))
        #expect(n(last: t0.addingTimeInterval(-90_000)) == t0.addingTimeInterval(15))              // overdue
        #expect(n(last: t0.addingTimeInterval(5_000)) == t0.addingTimeInterval(15))                // future → due
        #expect(UpdaterState().autoCheck && UpdaterState().skippedVersion == nil)
    }

    @Test("V12-AC-35 old workspace files without updates still decode, defaults on")
    func stateCompat() throws {
        let s = WorkspaceState(home: URL(fileURLWithPath: "/h"), volumes: [])
        var json = try #require(try JSONSerialization.jsonObject(with: s.encoded()) as? [String: Any])
        #expect(json.removeValue(forKey: "updates") != nil)
        let old = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: old).updates == UpdaterState())
        var t = s; t.updates.autoCheck = false; t.updates.skippedVersion = "1.2.0"
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: t.encoded()).updates == t.updates)
    }

    static func facts(id: String = "dev.kryhut.KryCommander", v: String = "1.2.0", b: String = "2", team: String? = "TEAM1") -> BundleFacts {
        BundleFacts(bundleID: id, shortVersion: v, buildVersion: b, teamID: team)
    }
    static let running = facts(v: "1.1.0", b: "1")
    static let rel = AppVersion("1.2.0")!

    @Test("V12-AC-37 an empty running Team ID (unsigned build) refuses, even if the candidate's is empty too")
    func emptyTeam() {
        let empty = Self.facts(team: "")
        #expect(UpdateCandidate.validateTeam(running: empty, candidate: empty) == .teamMismatch)
        #expect(UpdateCandidate.validateTeam(running: empty, candidate: Self.facts()) == .teamMismatch)
        #expect(UpdateCandidate.validateTeam(running: Self.facts(), candidate: Self.facts()) == nil)
    }

    @Test("V12-AC-36 candidate validation")
    func candidate() {
        func v(_ c: BundleFacts, run: BundleFacts = UpdateLogicTests.running, rel: AppVersion = UpdateLogicTests.rel) -> UpdateRefusal? {
            UpdateCandidate.validate(running: run, candidate: c, releaseVersion: rel)
        }
        #expect(v(Self.facts()) == nil)
        #expect(v(Self.facts(id: "other.app")) == .bundleMismatch)
        #expect(v(Self.facts(team: nil)) == .teamMismatch)
        #expect(v(Self.facts(team: "OTHER")) == .teamMismatch)
        #expect(v(Self.facts(), run: Self.facts(v: "1.1.0", b: "1", team: nil)) == .teamMismatch)   // running app unsigned
        #expect(v(Self.facts(v: "1.1.0", b: "1"), rel: AppVersion("1.1.0")!) == .notNewer)           // equal
        #expect(v(Self.facts(v: "1.0.0", b: "9"), rel: AppVersion("1.0.0")!) == .notNewer)           // downgrade, bigger build
        #expect(v(Self.facts(v: "1.2.0", b: "1")) == .notNewer)                                      // newer version, build not grown
        #expect(v(Self.facts(v: "1.1.0", b: "2"), rel: AppVersion("1.1.0")!) == nil)                 // same version, newer build
        #expect(v(Self.facts(v: "1.3.0", b: "3")) == .versionMismatch)                                // tag says 1.2.0
        #expect(v(Self.facts(b: "x")) == .notNewer)
    }

    @Test("V12-AC-38 key and signature parsing")
    func keys() {
        func b64(_ n: Int) -> String { Data(repeating: 1, count: n).base64EncodedString() }
        #expect(UpdateSignature.publicKey(fromText: b64(32) + "\n")?.count == 32)
        #expect(UpdateSignature.publicKey(fromText: "  " + b64(32) + " \n\n")?.count == 32)
        #expect(UpdateSignature.signature(from: b64(64) + "\n")?.count == 64)
        for bad in ["", b64(31), b64(33), b64(64), "not base64!", "PLACEHOLDER", "# placeholder\n" + b64(32), b64(32) + "\n" + b64(32)] {
            #expect(UpdateSignature.publicKey(fromText: bad) == nil, "\(bad)")
        }
        #expect(UpdateSignature.signature(from: b64(32)) == nil && UpdateSignature.signature(from: "") == nil)
    }

    @Test("V12-AC-39 download size check")
    func size() {
        #expect(DownloadCheck.validate(size: 100, expected: 100, cap: 1024) == nil)
        #expect(DownloadCheck.validate(size: 99, expected: 100, cap: 1024) == .badSize)
        #expect(DownloadCheck.validate(size: 101, expected: 100, cap: 1024) == .badSize)
        #expect(DownloadCheck.validate(size: 2000, expected: 2000, cap: 1024) == .badSize)        // over cap although sizes agree
        #expect(DownloadCheck.validate(size: 0, expected: 0, cap: 1024) == .badSize)
        #expect(DownloadCheck.dmgCap == 300 * 1024 * 1024 && DownloadCheck.sigCap == 1024)
    }

    @Test("V12-AC-40 install target")
    func target() {
        func d(_ p: String) -> InstallTarget.Decision { InstallTarget.decide(bundleURL: URL(fileURLWithPath: p)) }
        #expect(d("/Applications/KryCommander.app") == .replace)
        #expect(d("/Applications/KryCommander.app/") == .replace)
        for p in ["/private/var/folders/x/AppTranslocation/ABC/d/KryCommander.app", "/Volumes/KryCommander 1.2.0/KryCommander.app",
                  "/Users/a/Applications/KryCommander.app", "/Applications/Sub/KryCommander.app", "/Applications/KryCommander 2.app",
                  "/Applications/../tmp/KryCommander.app"] {
            #expect(d(p) == .refuse(.notInApplications), "\(p)")
        }
    }

    @Test("V12-AC-34 Homebrew detection by Caskroom entries")
    func brew() {
        #expect(HomebrewInstall.isManaged(caskroomEntries: ["foo", "krycommander"]))
        #expect(!HomebrewInstall.isManaged(caskroomEntries: ["foo", "krycommander-nightly"]))
        #expect(!HomebrewInstall.isManaged(caskroomEntries: []))
    }

    @Test("V12-AC-37 every refusal has en and cs strings")
    func refusalStrings() throws {
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for r in UpdateRefusal.allCases { #expect(en.contains(r.localizationKey) && cs.contains(r.localizationKey), "\(r)") }
    }
}
