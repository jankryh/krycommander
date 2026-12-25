import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15ListingTests {
    static let utc = TimeZone(identifier: "UTC")!
    static let nas = RemoteServer(user: "jan", host: "nas.example.com", port: nil)
    static func parse(_ s: String) throws -> SFTPListing.Result { try SFTPListing.parse(s, referenceYear: 2026, timeZone: utc) }

    static let fixture = """
    sftp> ls -lan "/srv/data"
    drwxr-xr-x    5 1000     1000         4096 Dec 24 10:15 .
    drwxr-xr-x    3 0        0            4096 Jan  3  2025 ..
    drwxr-xr-x    2 1000     1000         4096 Dec 24 10:15 photos
    -rw-r--r--    1 1000     1000       123456 Dec 24  2025 report.pdf
    -rw-------    1 1000     1000            0 Mar  9 08:00  leading and trailing 
    -rw-r--r--    1 1000     1000           10 Mar  9 08:01 -rf
    -rw-r--r--    1 1000     1000           11 Mar  9 08:02 žluťoučký kůň 😀.txt
    lrwxrwxrwx    1 1000     1000            7 Mar  9 08:03 link -> photos
    -rw-r--r--    1 1000     1000            5 Mar  9 08:04 say "hi" it's *.txt
    -rwxr-xr-x    1 1000     1000            5 Mar  9 08:05 tab\\011here
    -rw-r--r--    1 1000     1000            5 Mar  9 08:06 back\\slash

    """

    @Test("V15-AC-05 files, folders, symlinks, dates in both forms, hostile names keep exactly their text; . and .. dropped; echo and blank lines skipped")
    func fixtureParse() throws {
        let r = try Self.parse(Self.fixture)
        #expect(r.items.map(\.name) == ["photos", "report.pdf", " leading and trailing ", "-rf", "žluťoučký kůň 😀.txt", "link -> photos",
                                       "say \"hi\" it's *.txt", "tab\there", "back\\slash"])
        let by = Dictionary(uniqueKeysWithValues: r.items.map { ($0.name, $0) })
        #expect(by["photos"]?.kind == .directory && by["report.pdf"]?.size == 123456 && by["-rf"]?.kind == .file)
        #expect(by["link -> photos"]?.kind == .symlink)   // see the symlink test: the target text is part of the name here only without " -> " handling
        var cal = Calendar(identifier: .gregorian); cal.timeZone = Self.utc
        #expect(cal.dateComponents([.year, .month, .day, .hour, .minute], from: by["photos"]!.modified) == DateComponents(year: 2026, month: 12, day: 24, hour: 10, minute: 15))
        #expect(cal.dateComponents([.year, .month, .day], from: by["report.pdf"]!.modified) == DateComponents(year: 2025, month: 12, day: 24))
        #expect(by["report.pdf"]?.permissions == 0o644 && by["photos"]?.permissions == 0o755 && by["report.pdf"]?.owner == "1000")
        #expect(r.unsafeDropped == 0)
    }

    @Test("V15-AC-05 real sftp output (captured against OpenSSH 10.x): every name carries the listed folder in front, and that folder part is \\ooo-escaped too")
    func prefixed() throws {
        let cap = """
        sftp> ls -lan "/srv/d \\303\\251"
        drwxr-xr-x    ? 1000     1000           25 Dec 25 16:48 /srv/d \\303\\251/.
        drwxr-xr-x    ? 1000     1000           57 Dec 25 16:48 /srv/d \\303\\251/..
        -rw-r--r--    ? 1000     1000            2 Dec 25 16:48 /srv/d \\303\\251/in side.txt
        -rw-r--r--    ? 1000     1000            2 Dec 25 16:48 /srv/d \\303\\251/\\305\\276lu\\305\\245.txt

        """
        let r = try SFTPListing.parse(cap, referenceYear: 2026, timeZone: Self.utc, directory: RemotePath("/srv/d é"))
        #expect(r.items.map(\.name) == ["in side.txt", "žluť.txt"])
        let root = try SFTPListing.parse("-rw-r--r--    ? 1000     1000            2 Dec 25 16:48 /x\n", referenceYear: 2026, timeZone: Self.utc, directory: .root)
        #expect(root.items.map(\.name) == ["x"])
    }

    @Test("V15-AC-05 a raw newline in a name: the continuation line is joined and flagged; a first non-entry line fails closed")
    func newline() throws {
        let r = try Self.parse("-rw-r--r--    1 1000     1000            1 Mar  9 08:00 two\nlines.txt\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 ok.txt\n")
        #expect(r.items.map(\.name) == ["two\nlines.txt", "ok.txt"] && r.items.map(\.safety) == [.unaddressable, .ok])
        #expect(r.items[0].display == "two\\nlines.txt")
        #expect(throws: CoreError.self) { try Self.parse("garbage line\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 a\n") }
        #expect(throws: CoreError.self) { try Self.parse("-rw-r--r--    1 1000     1000       x1 Mar  9 08:00 a\n") }
    }

    @Test("V15-AC-05 a forged entry inside a newline name cannot shadow a real file of that name")
    func forged() throws {
        let r = try Self.parse("-rw-r--r--    1 1000     1000            1 Mar  9 08:00 a\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 evil\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 x\n")
        #expect(r.items.count == 3)
        let dup = try Self.parse("-rw-r--r--    1 1000     1000            1 Mar  9 08:00 same\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 same\n")
        #expect(dup.items.map(\.safety) == [.ambiguous, .ambiguous])
    }

    @Test("V15-AC-05 \\ooo escapes decode to bytes; non-UTF-8 and device rows")
    func escapes() throws {
        let r = try Self.parse("-rw-r--r--    1 1000     1000            1 Mar  9 08:00 caf\\303\\251\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 ctl\\001x\n")
        #expect(r.items.map(\.name) == ["café", "ctl\u{1}x"] && r.items.map(\.safety) == [.ok, .unaddressable])
        #expect(r.items[1].display == "ctl\\001x")
        #expect(try Self.parse("crw-rw-rw-    1 0        0               0 Mar  9 08:00 null\n").items.map(\.safety) == [.special])   // shown, never transferred
    }

    @Test("V15-AC-06 names with / or NUL are dropped and counted; a backslash is ambiguous; control characters unaddressable; every planner call on them throws")
    func safety() throws {
        let r = try Self.parse("-rw-r--r--    1 1000     1000            1 Mar  9 08:00 a/b\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 nul\\000x\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 b\\\\s\n-rw-r--r--    1 1000     1000            1 Mar  9 08:00 fine\n")
        #expect(r.unsafeDropped == 2 && r.items.map(\.name) == ["b\\\\s", "fine"] && r.items.map(\.safety) == [.ambiguous, .ok])
        #expect(RemoteName.safety("x\ty") == .unaddressable && RemoteName.safety("plain") == .ok && RemoteName.isDroppable("..") && RemoteName.isDroppable(""))
    }

    @Test("V15-AC-07 RemotePath normalizes, never goes above /, parent and appending")
    func path() throws {
        #expect(try RemotePath("/a//b/./c/../d").path == "/a/b/d" && RemotePath("/../..").path == "/" && RemotePath("/").isRoot)
        #expect(try RemotePath("/a/b").parent.path == "/a" && RemotePath("/a").parent.path == "/" && RemotePath.root.parent.isRoot)
        #expect(try RemotePath("/a").appending("b c").path == "/a/b c" && RemotePath.root.appending("x").path == "/x")
        for bad in ["", "..", ".", "a/b", "x\0"] { #expect(throws: CoreError.self) { try RemotePath("/a").appending(bad) } }
        #expect(throws: CoreError.self) { try RemotePath("rel") }
        let login = try RemotePath("/home/jan")
        #expect(try RemotePath(urlPath: "", login: login) == login && RemotePath(urlPath: "/~/src", login: login).path == "/home/jan/src" && RemotePath(urlPath: "/etc", login: login).path == "/etc")
        #expect(try RemotePath("/a/b").isInside(RemotePath("/a")) && !RemotePath("/ab").isInside(RemotePath("/a")) && RemotePath("/x").isInside(.root))
    }

    @Test("V15-AC-07 browser rows: URLs, kinds, hidden, .. except at /, marks without device and inode")
    func browser() throws {
        let r = try Self.parse(Self.fixture + "-rw-r--r--    1 1000     1000            2 Mar  9 08:07 .hidden\n")
        let dir = try RemotePath("/srv/data")
        let shown = SFTPBrowser.entries(r, at: dir, server: Self.nas, showHidden: false)
        #expect(shown.first?.name == ".." && shown.first?.url.absoluteString == "sftp://jan@nas.example.com/srv" && !shown.contains { $0.name == ".hidden" })
        let all = SFTPBrowser.entries(r, at: dir, server: Self.nas, showHidden: true)
        let h = try #require(all.first { $0.name == ".hidden" })
        #expect(h.isHidden && h.mark.device == 0 && h.mark.inode == 0 && h.mark.size == 2)
        let sp = try #require(all.first { $0.name == "report.pdf" })
        #expect(sp.url.absoluteString == "sftp://jan@nas.example.com/srv/data/report.pdf" && Self.nas.path(of: sp.url)?.path == "/srv/data/report.pdf")
        let odd = try #require(all.first { $0.name.hasPrefix("say") })
        #expect(Self.nas.path(of: odd.url)?.path == "/srv/data/say \"hi\" it's *.txt")
        #expect(SFTPBrowser.entries(r, at: .root, server: Self.nas, showHidden: false).first?.name != "..")
    }
}

@Suite struct V15ErrorTests {
    @Test("V15-AC-08 stderr fixtures map to the cases; status 0 is nil; every case has en and cs keys; the excerpt is capped")
    func classify() throws {
        func c(_ p: SSHError.Phase, _ e: String) -> SSHError? { SSHError.classify(phase: p, status: 255, stderr: e) }
        #expect(c(.connect, "Host key verification failed.\n") == .hostKeyUnknown)
        #expect(c(.connect, "@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@\n...\nHost key verification failed.\n") == .hostKeyChanged)
        #expect(c(.connect, "jan@nas: Permission denied (publickey).\n") == .authFailed)
        #expect(c(.connect, "jan@nas: Permission denied (publickey,password).\n") == .authFailed)
        #expect(c(.connect, "jan@nas: Permission denied (password).\n") == .passwordOnly)
        #expect(c(.connect, "jan@nas: Permission denied (keyboard-interactive).\n") == .passwordOnly)
        #expect(c(.connect, "ssh: connect to host nas port 22: Operation timed out\n") == .timedOut)
        #expect(c(.connect, "ssh: connect to host nas port 22: Connection refused\n") == .refused)
        #expect(c(.connect, "ssh: Could not resolve hostname nas: nodename nor servname provided, or not known\n") == .hostNotFound)
        #expect(c(.operation, "remote readdir(\"/x\"): No such file or directory\n") == .noSuchFile)
        #expect(c(.operation, "remote open(\"/x\"): Permission denied\n") == .permissionDenied)
        #expect(c(.connect, "remote open: Permission denied\n") == .authFailed)
        #expect(SSHError.classify(phase: .connect, status: 0, stderr: "anything") == nil)
        guard case .other(let t)? = c(.operation, String(repeating: "x", count: 5000)) else { Issue.record("not other"); return }
        #expect(t.count == 500)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for k in SSHError.allLocalizationKeys { #expect(en.contains(k) && cs.contains(k), "\(k)") }
        let all: [SSHError] = [.hostKeyUnknown, .hostKeyChanged, .hostKeyViaProxy, .authFailed, .passwordOnly, .timedOut, .refused, .hostNotFound, .noSuchFile, .permissionDenied, .other("x")]
        #expect(Set(all.map(\.localizationKey)) == Set(SSHError.allLocalizationKeys))
    }
}

@Suite struct V15HostKeyTests {
    static let scan = """
    # nas.example.com:2222 SSH-2.0-OpenSSH_9.6

    [nas.example.com]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOlTQZ8sCR0EQVCpPAaJcX0XZfZrcL7X1q4D5a0bJ3pA
    [nas.example.com]:2222 ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC7
    not a key line
    """
    @Test("V15-AC-09 exact scan and fingerprint argv; comments and junk ignored; fingerprints; trust lines; append only to the given file")
    func trust() throws {
        let s = RemoteServer(user: "jan", host: "nas.example.com", port: 2222)
        #expect(HostKeyTrust.scanCommand(.init(host: "nas.example.com", port: 2222)) == LaunchSpec(executable: "/usr/bin/ssh-keyscan", arguments: ["-T", "10", "-p", "2222", "--", "nas.example.com"], environment: ["LC_ALL": "C"]))
        #expect(HostKeyTrust.scanCommand(.init(host: "h", port: 22)).arguments == ["-T", "10", "--", "h"])
        let keys = HostKeyTrust.parseScan(Self.scan)
        #expect(keys.map(\.type) == ["ssh-ed25519", "ssh-rsa"])
        let fp = HostKeyTrust.fingerprintCommand(keys)
        #expect(fp.arguments == ["-l", "-f", "-"] && fp.stdin?.hasSuffix("\n") == true && fp.executable == "/usr/bin/ssh-keygen")
        #expect(HostKeyTrust.parseFingerprints("256 SHA256:abcDEF+/123 nas.example.com (ED25519)\n3072 SHA256:zzz nas.example.com (RSA)\njunk\n") == ["ED25519 SHA256:abcDEF+/123", "RSA SHA256:zzz"])
        #expect(HostKeyTrust.trustLines(keys, target: .init(host: "nas.example.com", port: 2222)).first?.hasPrefix("[nas.example.com]:2222 ssh-ed25519 ") == true)
        let plain = HostKeyTrust.trustLines(HostKeyTrust.parseScan("nas.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOlT"), target: .init(host: "nas.example.com", port: 22))
        #expect(plain == ["nas.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOlT"])

        let home = try TempDir.make([".ssh/known_hosts": .file("old.example.com ssh-ed25519 AAAA\n")])
        let before = try Data(contentsOf: home.path(".ssh/known_hosts"))
        let mine = home.path(".ssh/kc/known_hosts")
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = HostKeyTrust.trustLines(keys, target: .init(host: "nas.example.com", port: 2222))
        try HostKeyTrust.append(lines, to: mine); try HostKeyTrust.append(lines, to: mine)
        #expect(try String(contentsOf: mine, encoding: .utf8) == lines.joined(separator: "\n") + "\n")
        #expect(try Data(contentsOf: home.path(".ssh/known_hosts")) == before)
        #expect((try FileManager.default.attributesOfItem(atPath: mine.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}

@Suite struct V15ConfigHostsTests {
    @Test("V15-AC-10 Host aliases: several per line, patterns skipped, quotes, any case, = form, comments, Match ignored, Include one level deep, sorted unique")
    func hosts() {
        let cfg = """
        # comment
        Host a b
          HostName x
        host "quoted name" *.example.com !bad ? c
        HOST=eq # trailing
        Host=eq2
        Match host foo
          User x
        Include extra/*.conf
        Include /abs/never
        Host a
        """
        var asked: [String] = []
        let r = SSHConfigHosts.parse(cfg, include: { p in asked.append(p); return p == "extra/*.conf" ? ["Host from-inc\nInclude nested\nHost inc2\n"] : [] })
        #expect(r == ["a", "b", "c", "eq", "eq2", "from-inc", "inc2", "quoted name"])
        #expect(asked == ["extra/*.conf", "/abs/never"])   // the nested Include inside an included file is not followed
    }
}

@Suite struct V15AliasHostKeyTests {
    static let alias = RemoteServer(user: nil, host: "kcalias", port: nil)
    static let keyLine = "[10.0.0.5]:2223 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOlT"

    @Test("V15-AC-17 ssh -G output: HostName and Port win, HostKeyAlias wins, a proxy and bad fields are refused")
    func parse() {
        #expect(HostKeyTrust.parseResolved("user svc\nhostname 10.0.0.5\nport 2223\nproxyjump none\n") == .target(.init(host: "10.0.0.5", port: 2223)))
        #expect(HostKeyTrust.parseResolved("hostname h\nport 22\nhostkeyalias nas-key\n") == .target(.init(host: "h", port: 22, hostKeyAlias: "nas-key")))
        #expect(HostKeyTrust.parseResolved("hostname h\nport 22\nproxyjump jump.example.com\n") == .viaProxy)
        #expect(HostKeyTrust.parseResolved("hostname h\nport 22\nproxycommand nc %h %p\n") == .viaProxy)
        for bad in ["hostname -oProxyCommand=x\nport 22\n", "hostname a b\nport 22\n", "hostname h\nport 0\n", "hostname h\nport x\n", "port 22\n", "hostname h\nport 22\nhostkeyalias -x\n"] {
            #expect(HostKeyTrust.parseResolved(bad) == .invalid, "\(bad)")
        }
        #expect(HostKeyTrust.resolveCommand(Self.alias).arguments == ["-G", "--", "kcalias"])
    }

    @Test("V15-AC-17 an alias is resolved first: the scan goes to HostName and -p, the trust line is [hostname]:port")
    func alias() async throws {
        let run = ScriptedRunner { spec in
            if spec.arguments.first == "-G" { return V15SessionTests.ok("hostname 10.0.0.5\nport 2223\nproxyjump none\n") }
            if spec.executable.hasSuffix("keyscan") { return V15SessionTests.ok(Self.keyLine + "\n") }
            if spec.executable.hasSuffix("keygen") { return V15SessionTests.ok("256 SHA256:abc x (ED25519)\n") }
            return ProcessResult(status: 255, stderr: "Host key verification failed.\n")
        }
        let keep = try TempDir(); let d = ControlPathPolicy.Directory(path: keep.url.path)
        let s = SFTPSession(server: Self.alias, directory: d, runner: run)
        guard case .needsHostKey = await s.connect() else { Issue.record("no fingerprint step"); return }
        let scan = try #require(run.calls.first { $0.executable.hasSuffix("keyscan") })
        #expect(scan.arguments == ["-T", "10", "-p", "2223", "--", "10.0.0.5"])
        _ = await s.trustAndConnect()
        #expect(try String(contentsOfFile: d.knownHosts, encoding: .utf8) == "[10.0.0.5]:2223 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOlT\n")
        withExtendedLifetime(keep) {}
    }

    @Test("V15-AC-17 HostKeyAlias is the name written to known_hosts; a ProxyJump is its own failure and nothing is scanned")
    func aliasAndProxy() async throws {
        #expect(HostKeyTrust.trustLines(HostKeyTrust.parseScan(Self.keyLine), target: .init(host: "10.0.0.5", port: 2223, hostKeyAlias: "nas-key")) == ["nas-key ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOlT"])
        let run = ScriptedRunner { spec in
            spec.arguments.first == "-G" ? V15SessionTests.ok("hostname h\nport 22\nproxyjump jump\n") : ProcessResult(status: 255, stderr: "Host key verification failed.\n")
        }
        #expect(await SFTPSession(server: Self.alias, directory: V15SessionTests.dir, runner: run).connect() == .failed(.hostKeyViaProxy))
        #expect(run.kinds == ["master", "resolve"])
    }

    @Test("m1 a FIFO or socket row is listed as special instead of failing the whole folder; a planner excludes it")
    func special() async throws {
        let r = try SFTPListing.parse("sftp> ls -lan \"/tmp\"\nprw-r--r--    ? 1000 1000 0 Dec 25 18:36 /tmp/fifo\nsrwxr-xr-x    1 1000 1000 0 Dec 25 18:36 /tmp/sock\n-rw-r--r--    1 1000 1000 1 Dec 25 18:36 /tmp/f\n", referenceYear: 2026, timeZone: V15ListingTests.utc, directory: try RemotePath("/tmp"))
        #expect(r.items.map(\.name) == ["fifo", "sock", "f"] && r.items.map(\.safety) == [.special, .special, .ok])
        #expect(throws: CoreError.self) { try V15ListingTests.parse("prw-r--r-- garbage\n") }
    }
}
