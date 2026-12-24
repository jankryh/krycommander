import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct NetworkTests {
    /// Builds a URL with embedded credentials at run time, so no `user:password@` literal sits in the source
    /// (secret scanners flag those even when the values are fake).
    static func creds(_ scheme: String, _ user: String, _ password: String, _ rest: String) -> String {
        [scheme, "://", user, ":", password, "@", rest].joined()
    }

    @Test("V13-AC-52 ServerURL accepts mount schemes, ports, IPv6; bare host means smb; trims", arguments: [
        ("smb://nas.local/share", "smb://nas.local/share"), ("nfs://host/path", "nfs://host/path"), ("afp://host", "afp://host"),
        ("https://host/dav", "https://host/dav"), ("smb://nas.local:4455/share/", "smb://nas.local:4455/share"),
        ("nas.local/share", "smb://nas.local/share"), ("  smb://NAS.local/Share  ", "smb://nas.local/Share"),
        ("smb://[fe80::1]/s", "smb://[fe80::1]/s"), ("https://[::1]:8443/dav", "https://[::1]:8443/dav"),
        ("smb://jan@nas.local/share", "smb://jan@nas.local/share"), ("SMB://nas.local", "smb://nas.local"),
    ])
    func accepts(raw: String, normalized: String) throws {
        #expect(try ServerURL.parse(raw).string == normalized)
    }

    @Test("V13-AC-52 ServerURL refuses other schemes, empty host, bad ports, and any embedded password", arguments: [
        "http://host/dav", "ftp://host", "sftp://host", "file:///etc", "vnc://host", "javascript://x", "",  "   ", "smb://", "smb:///share",
        "smb://nas.local:0/s", "smb://nas.local:99999/s", "smb://nas.local:x/s", "smb://fe80::1/s", "smb://[fe80::1/s", "smb://a b/c",
        Self.creds("smb", "user", "pw", "nas.local/share"), ["nas.local", ":", "pw", "@x/y"].joined(), Self.creds("https", "u", "", "host/dav"), "smb://a\nb",
    ])
    func refuses(raw: String) {
        #expect(throws: CoreError.self) { try ServerURL.parse(raw) }
    }

    @Test("V13-AC-52 the error for a rejected address never contains a password")
    func noPasswordInError() {
        do { _ = try ServerURL.parse(Self.creds("smb", "jan", "s3cret", "nas.local/s")); Issue.record("accepted") }
        catch { #expect(!"\(error)".contains("s3cret")) }
    }

    @Test("V13-AC-53 recent servers: deduplicated by normalized URL, newest first, capped at 10")
    func recent() throws {
        var n = NetworkState()
        for i in 0..<12 { n.visit(try ServerURL.parse("smb://h\(i).local/s")) }
        #expect(n.recent.count == 10 && n.recent.first?.host == "h11.local" && n.recent.last?.host == "h2.local")
        n.visit(try ServerURL.parse("SMB://H5.local/s/"))
        #expect(n.recent.count == 10 && n.recent.first?.host == "h5.local" && n.recent.filter { $0.host == "h5.local" }.count == 1)
    }

    @Test("V13-AC-53 saved servers: add, duplicate refused, rename, move, remove")
    func saved() throws {
        var n = NetworkState()
        let a = try ServerURL.parse("smb://a.local/x"), b = try ServerURL.parse("nfs://b.local/y")
        #expect(n.save(a) && n.save(b, name: " NAS ") && !n.save(a))
        #expect(n.saved.map(\.name) == ["a.local/x", "NAS"])
        n.rename(b.string, to: "Backup"); n.rename(b.string, to: "  ")
        #expect(n.saved[1].name == "Backup")
        n.move(from: 1, to: 0); n.move(from: 5, to: 0)
        #expect(n.saved.map(\.id) == [b.string, a.string])
        n.remove(b.string)
        #expect(n.saved.map(\.id) == [a.string])
    }

    @Test("V13-AC-53 round-trip in WorkspaceState; a 1.2 file decodes with empty lists; no password field in the JSON")
    func persistence() throws {
        var s = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        s.network.save(try ServerURL.parse("smb://jan@nas.local/share"), name: "NAS"); s.network.visit(try ServerURL.parse("afp://old.local"))
        let data = try s.encoded()
        let back = try JSONDecoder().decode(WorkspaceState.self, from: data)
        #expect(back.network == s.network)
        let json = String(decoding: data, as: UTF8.self).lowercased()
        #expect(!json.contains("password") && !json.contains("passwd") && !json.contains("secret"))
        var obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "network")
        let old = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.network.recent.isEmpty && old.network.saved.isEmpty)
    }

    @Test("V13-AC-53 a hand-edited file cannot smuggle a password or another scheme into the model")
    func tampered() throws {
        let j = #"{"recent":["# + "\"" + Self.creds("smb", "u", "pw", "h.local/s") + "\"" + #","http://h/x","smb://ok.local/s"],"saved":[{"name":"x","server":"ftp://h"},{"name":"y","server":"nfs://n.local/p"}]}"#
        let n = try JSONDecoder().decode(NetworkState.self, from: Data(j.utf8))
        #expect(n.recent.map(\.string) == ["smb://ok.local/s"] && n.saved.map(\.id) == ["nfs://n.local/p"])
    }

    @Test("V13-AC-54 MountAttempt: completed, failed, timed out, cancelled")
    func attempt() {
        let t0 = Date(timeIntervalSince1970: 1000), mp = URL(fileURLWithPath: "/m/share")
        var a = MountAttempt(); a.start(now: t0)
        #expect(a.complete(mountPoint: mp) == .accepted && a.state == .completed(mp))
        var f = MountAttempt(); f.start(now: t0)
        #expect(f.fail(code: 60) == .accepted && f.state == .failed(60))
        var t = MountAttempt(timeout: 30); t.start(now: t0)
        #expect(!t.tick(now: t0.addingTimeInterval(29.9)) && t.isRunning)
        #expect(t.tick(now: t0.addingTimeInterval(30)) && t.state == .timedOut)
        var c = MountAttempt(); c.start(now: t0); c.cancel()
        #expect(c.state == .cancelled)
    }

    @Test("V13-AC-54 a completion after timeout or cancel is ignored and reported as a late mount; results after the end are ignored")
    func late() {
        let t0 = Date(timeIntervalSince1970: 0), mp = URL(fileURLWithPath: "/m/s")
        var t = MountAttempt(timeout: 5); t.start(now: t0); t.tick(now: t0.addingTimeInterval(6))
        #expect(t.complete(mountPoint: mp) == .lateMount(mp) && t.state == .timedOut)
        #expect(t.fail(code: 1) == .ignored)
        var c = MountAttempt(); c.start(now: t0); c.cancel()
        #expect(c.complete(mountPoint: mp) == .lateMount(mp) && c.state == .cancelled)
        var d = MountAttempt(); d.start(now: t0); _ = d.complete(mountPoint: mp)
        #expect(d.complete(mountPoint: mp) == .ignored && !d.tick(now: t0.addingTimeInterval(999)))
        d.cancel(); #expect(d.state == .completed(mp))      // cancel after the end changes nothing
    }

    @Test("V13-AC-54 NetFS codes map to localization keys that exist in en and cs")
    func errorKeys() throws {
        #expect(MountAttempt.errorKey(code: 80) == "network.error.auth" && MountAttempt.errorKey(code: 65) == "network.error.host")
        #expect(MountAttempt.errorKey(code: 60) == "network.error.timeout" && MountAttempt.errorKey(code: 89) == "network.error.cancelled")
        #expect(MountAttempt.errorKey(code: 12345) == "network.error.other")
        for l in ["en", "cs"] { let k = try LocalizationTests.keys(l); for e in MountAttempt.errorKeys { #expect(k.contains(e), "\(l) \(e)") } }
    }

    static func v(_ n: String, net: Bool = false, int: Bool = true, eject: Bool = false, boot: Bool = false) -> VolumeFacts {
        VolumeFacts(name: n, url: URL(fileURLWithPath: "/v/\(n)"), isNetwork: net, isInternal: int, isEjectable: eject, isBoot: boot)
    }

    @Test("V13-AC-55 volumes grouped network / external / internal, sorted by name, boot first; eject only for ejectable or network")
    func volumes() {
        let all = [Self.v("zeta", net: true), Self.v("USB b", int: false, eject: true), Self.v("Data"), Self.v("Macintosh HD", boot: true),
                   Self.v("alpha", net: true), Self.v("usb a", int: false, eject: true), Self.v("Zed"), Self.v("Dock", eject: true)]
        let s = VolumeList.sections(all)
        #expect(s.map(\.kind) == [.network, .external, .local])
        #expect(s[0].volumes.map(\.name) == ["alpha", "zeta"] && s[1].volumes.map(\.name) == ["Dock", "usb a", "USB b"])
        #expect(s[2].volumes.map(\.name) == ["Macintosh HD", "Data", "Zed"])
        #expect(all.filter(\.canEject).map(\.name).sorted() == ["Dock", "USB b", "alpha", "usb a", "zeta"])
        #expect(!Self.v("Macintosh HD", net: true, boot: true).canEject && !Self.v("Data").canEject)
        #expect(VolumeList.sections([]).isEmpty)
    }

    @Test("V13-AC-55 a mounted share is found by its remount URL, ignoring user, password and case")
    func mountedLookup() throws {
        var m = Self.v("share", net: true); m.remoteURL = URL(string: Self.creds("smb", "jan", "x", "NAS.local/Share"))
        let s = try ServerURL.parse("smb://nas.local/share")
        #expect(VolumeList.mounted(s, in: [Self.v("other"), m])?.name == "share")
        #expect(VolumeList.mounted(try ServerURL.parse("smb://nas.local/other"), in: [m]) == nil)
        #expect(VolumeList.mounted(s, in: [Self.v("local")]) == nil)
    }

    @Test("V13-AC-56 RailSection network and volumes exist; collapsed state round-trips; a 1.2 file decodes")
    func rail() throws {
        #expect(RailSection.allCases.contains(.network) && RailSection.allCases.contains(.volumes))
        var s = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        s.railCollapsed = [.network, .volumes]
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: s.encoded()).railCollapsed == [.network, .volumes])
        var obj = try #require(JSONSerialization.jsonObject(with: s.encoded()) as? [String: Any])
        obj["railCollapsed"] = ["places", "recentFiles"]; obj.removeValue(forKey: "network")
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).railCollapsed == [.places, .recentFiles])
    }
}

@Suite struct NetworkDecodeTests {
    @Test("a bad network.discovery value falls back to true and keeps the other workspace fields")
    func tolerantDiscovery() throws {
        var s = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        s.railWidth = 222
        var obj = try #require(JSONSerialization.jsonObject(with: s.encoded()) as? [String: Any])
        obj["network"] = ["discovery": "yes", "recent": [] as [String]]
        let d = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(d.network.discovery && d.railWidth == 222)
    }
}

@Suite struct ServerURLUserTests {
    @Test("an encoded colon or a second @ in the user part is refused like a password")
    func encodedPassword() {
        for s in ["smb://u%3Apw@h", "smb://u%3apw@h", "smb://u@@h"] { #expect(throws: CoreError.self) { try ServerURL.parse(s) }; }
        #expect((try? ServerURL.parse("smb://u@h"))?.user == "u")
    }
}

@Suite struct NetworkCommandTests {
    @Test("V13-AC-72 connectServer and the volume popups are registered with unique ids and slash names; discovery defaults on and round-trips")
    func commands() throws {
        for id in ["connectServer", "volumesLeft", "volumesRight"] { #expect(CommandRegistry.byID(id) != nil, "\(id)") }
        #expect(CommandRegistry.byID("connectServer")?.slash == "connect" && CommandRegistry.byID("connectServer")?.shortcut == "⌘K")
        #expect(NetworkState().discovery)
        var n = NetworkState(); n.discovery = false
        #expect(try JSONDecoder().decode(NetworkState.self, from: JSONEncoder().encode(n)).discovery == false)
    }
}
