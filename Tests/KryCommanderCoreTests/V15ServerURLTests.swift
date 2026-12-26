import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15ServerURLTests {
    @Test("V15-AC-01 sftp URLs are accepted and normalized; isMountable is false only for sftp", arguments: [
        ("sftp://nas.local", "sftp://nas.local"), ("sftp://jan@nas.local:2222/volume1/foto", "sftp://jan@nas.local:2222/volume1/foto"),
        ("sftp://myalias/~/src", "sftp://myalias/~/src"), ("sftp://[fe80::1]:22/", "sftp://[fe80::1]:22"), ("SFTP://NAS.example.com/x/", "sftp://nas.example.com/x"),
    ])
    func accepts(raw: String, normalized: String) throws {
        let s = try ServerURL.parse(raw)
        #expect(s.string == normalized && s.scheme == .sftp && !s.isMountable)
    }

    @Test("V15-AC-01 only sftp is not mountable")
    func mountable() throws {
        for r in ["smb://h/s", "nfs://h/s", "afp://h/s", "https://h/dav"] { #expect(try ServerURL.parse(r).isMountable) }
    }

    @Test("V15-AC-01 sftp refuses a password, a host or user starting with -, spaces and control characters", arguments: [
        NetworkTests.creds("sftp", "jan", "pw", "nas.local/x"), NetworkTests.creds("sftp", "jan", "", "nas.local"), "sftp://-oProxyCommand=x/", "sftp://-jan@nas.local", "sftp://jan%3apw@nas.local",
        "sftp://nas local/x", "sftp://nas.local/a b", "sftp://nas.local/a\nb", "sftp://nas.local/a\u{7}b", "sftp://", "sftp://:22/x", "sftp://nas.local:0/",
    ])
    func refuses(raw: String) {
        #expect(throws: CoreError.self) { try ServerURL.parse(raw) }
    }

    @Test("V15-AC-01 ftp and ftps are refused with their own key")
    func ftp() {
        for r in ["ftp://nas.local", "FTPS://nas.local/x", NetworkTests.creds("ftp", "u", "p", "nas.local")] {
            #expect(throws: CoreError.ftpUnsupported) { try ServerURL.parse(r) }
        }
        #expect(CoreError.ftpUnsupported.localizationKey == "network.error.ftpUnsupported")
    }

    @Test("V15-AC-16 saved and recent sftp servers round-trip without any password; a 1.4 file decodes; action routes by scheme")
    func network() throws {
        var n = NetworkState()
        let s = try ServerURL.parse("sftp://jan@nas.local:2222/volume1"), smb = try ServerURL.parse("smb://nas.local/share")
        n.visit(s); n.save(s, name: "NAS"); n.save(smb)
        let json = try JSONEncoder().encode(n)
        #expect(!String(decoding: json, as: UTF8.self).lowercased().contains("password"))
        let back = try JSONDecoder().decode(NetworkState.self, from: json)
        #expect(back == n && back.recent == [s])
        #expect(back.saved.map(\.action) == [.openSFTP, .mount])
        let old = Data(#"{"recent":["smb://a/b"],"saved":[{"name":"A","server":"smb://a/b"}],"discovery":true}"#.utf8)
        #expect(try JSONDecoder().decode(NetworkState.self, from: old).saved.first?.action == .mount)
        // a hand-edited file with a password in an sftp address is dropped, not fatal
        let bad = Data((#"{"recent":["# + "\"" + NetworkTests.creds("sftp", "u", "pw", "h/x") + "\"" + #"],"saved":[]}"#).utf8)
        #expect(try JSONDecoder().decode(NetworkState.self, from: bad).recent.isEmpty)
    }
}
