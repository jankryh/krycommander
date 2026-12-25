import Testing
import Foundation
@testable import KryCommanderCore

/// Opt-in round trip against a real sshd with key auth (the system OpenSSH, no mocks):
/// `KC_PROBE=<user>@<host>:<port> KC_PROBE_KEY=<private key> KC_PROBE_ROOT=<folder on the server, readable and writable>`.
/// The folder should also hold a FIFO (`mkfifo`): the download plan must exclude it as `.special`.
/// Without them every test here is skipped, so `swift test` stays self-contained.
@Suite(.serialized) struct V15ProbeTests {
    static var cfg: (server: RemoteServer, key: String, root: String)? {
        let e = ProcessInfo.processInfo.environment
        guard let p = e["KC_PROBE"], let key = e["KC_PROBE_KEY"], let root = e["KC_PROBE_ROOT"],
              let url = try? ServerURL.parse("sftp://" + p) else { return nil }
        return (RemoteServer(url), key, root)
    }

    static func session(_ c: (server: RemoteServer, key: String, root: String), home: String) async throws -> SFTPSession {
        let dir = try ControlPathPolicy.directory(home: home, uid: UInt32(getuid()), facts: LocalSocketFS())
        let runner = ProcessSSHRunner(leadingArguments: ["-F", "/dev/null", "-i", c.key, "-o", "IdentitiesOnly=yes"])
        return SFTPSession(server: c.server, directory: dir, runner: runner)
    }

    @Test("V15 probe: connect with host key trust, list hostile names, download, upload, rename, mkdir, delete against a real sshd",
          .enabled(if: cfg != nil))
    func roundTrip() async throws {
        let c = try #require(Self.cfg)
        let home = try TempDir.make(["h/": .folder])
        let s = try await Self.session(c, home: home.path("h").path)
        // an unknown key is offered first; Trust writes only our own file
        let first = await s.connect()
        guard case .needsHostKey(let keys) = first else { Issue.record("expected the fingerprint step, got \(first)"); return }
        #expect(keys.allSatisfy { $0.fingerprint.contains("SHA256:") })
        #expect(await s.trustAndConnect() == .connected)
        let root = try RemotePath(c.root)
        let listing = try await s.list(root)
        let by = Dictionary(uniqueKeysWithValues: listing.items.map { ($0.name, $0) })
        for ok in ["a.txt", "-rf", "sp ace", "žluť 😀.txt", "say \"hi\" it's *.txt", "[x]?", "photos"] { #expect(by[ok]?.safety == .ok, "\(ok)") }
        #expect(by["back\\slash"]?.safety == .ambiguous && by["tab\there"]?.safety == .unaddressable && by["two\nlines"]?.safety == .unaddressable)
        #expect(by["link"]?.kind == .symlink && by["photos"]?.kind == .directory && by["a.txt"]?.size == 3)

        // download: hostile but addressable names land byte for byte; the others are excluded with a reason
        let t = try TempDir.make(["dst/": .folder, "j/": .folder])
        let trash = FolderTrash(root: t.url), journal = try Journal(directory: t.path("j"))
        let targets = try listing.items.map { try RemoteTarget(dir: root, item: $0) }.filter { $0.kind != .directory || $0.name == "photos" }
        let plan = try await RemotePlanner.download(targets, to: t.path("dst"), server: c.server, lister: s)
        #expect(Set(plan.excluded.map(\.reason)) == [.symlink, .ambiguous, .unaddressable, .special])
        let out = await RemoteExecutor(transport: s, trash: trash, journal: journal).execute(plan)
        #expect(out.status == .completed && out.failures.isEmpty, "\(out)")
        #expect(try String(contentsOf: t.path("dst/a.txt"), encoding: .utf8) == "hi\n")
        for n in ["-rf", "žluť 😀.txt", "say \"hi\" it's *.txt", "[x]?"] { #expect(FileManager.default.fileExists(atPath: t.path("dst/" + n).path), "\(n)") }
        #expect(!FileManager.default.fileExists(atPath: t.path("dst/link").path) && !FileManager.default.fileExists(atPath: t.path("dst/back\\slash").path))

        // upload under hostile names, then verify through a fresh listing
        let up = try TempDir.make(["u/up *1\"q\".txt": .file("U1"), "u/-dash": .file("U2"), "u/d é/in side.txt": .file("U3")])
        let probeName = "probe-up-" + UUID().uuidString.prefix(8)
        let dest = try root.appending(probeName)
        let mk = try await RemotePlanner.mkdir(probeName, in: root, server: c.server, lister: s)
        #expect(await RemoteExecutor(transport: s, trash: trash).execute(mk).status == .completed)
        let upPlan = try await RemotePlanner.upload(["up *1\"q\".txt", "-dash", "d é"].map { up.path("u/" + $0) }, to: dest, server: c.server, lister: s)
        let upOut = await RemoteExecutor(transport: s, trash: trash, journal: journal).execute(upPlan)
        #expect(upOut.status == .completed && upOut.failures.isEmpty, "\(upOut)")
        let after = try await s.list(dest).items.map(\.name).sorted()
        #expect(after == ["-dash", "d é", "up *1\"q\".txt"])          // no .kcpart left
        #expect(try await s.list(dest.appending("d é")).items.map(\.name) == ["in side.txt"])

        // rename, then delete everything we made (permanent, bottom-up)
        let item = try #require(try await s.list(dest).items.first { $0.name == "-dash" })
        let rn = try await RemotePlanner.rename(RemoteTarget(dir: dest, item: item), to: "renamed *x*", server: c.server, lister: s)
        #expect(await RemoteExecutor(transport: s, trash: trash).execute(rn).status == .completed)
        #expect(try await s.list(dest).items.map(\.name).contains("renamed *x*"))
        let login = try #require(await s.login)
        let del = try await RemotePlanner.delete([RemoteTarget(dir: root, item: try #require(try await s.list(root).items.first { $0.name == probeName }))], server: c.server, login: login, lister: s)
        #expect(del.isPermanent)
        let delOut = await RemoteExecutor(transport: s, trash: trash).execute(del)
        #expect(delOut.status == .completed && delOut.failures.isEmpty, "\(delOut)")
        #expect(try await s.list(root).items.map(\.name).contains(probeName) == false)
        // the user's real known_hosts was never touched
        #expect(!FileManager.default.fileExists(atPath: home.path("h/.ssh/known_hosts").path))
        await s.disconnect()
    }

    @Test("V15 probe: a ~/.ssh/config alias (HostName + Port) gets its fingerprint sheet; the trusted line is [hostname]:port", .enabled(if: cfg != nil))
    func aliasHostKey() async throws {
        let c = try #require(Self.cfg)
        let home = try TempDir.make(["h/": .folder])
        let conf = home.path("ssh_config")
        try "Host kcalias\n  HostName \(c.server.host)\n  Port \(c.server.port ?? 22)\n".write(to: conf, atomically: true, encoding: .utf8)
        // a short private folder of its own: the default one falls back to a shared /tmp/kc-<uid> that the other probe already trusted
        let own = "/tmp/kca-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: own, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: own) }
        let dir = ControlPathPolicy.Directory(path: own)
        let runner = ProcessSSHRunner(leadingArguments: ["-F", conf.path, "-i", c.key, "-o", "IdentitiesOnly=yes"])
        let s = SFTPSession(server: RemoteServer(user: c.server.user, host: "kcalias", port: nil), directory: dir, runner: runner)
        let st = await s.connect()
        guard case .needsHostKey = st else { Issue.record("no fingerprint sheet for the alias: \(st)"); return }
        #expect(await s.trustAndConnect() == .connected)
        let known = try String(contentsOfFile: dir.knownHosts, encoding: .utf8)
        #expect(known.hasPrefix("[\(c.server.host)]:\(c.server.port ?? 22) "), "\(known)")
        await s.disconnect()
    }

    @Test("V15 probe: a refused connection and a missing folder are classified from the real ssh output", .enabled(if: cfg != nil))
    func realErrors() async throws {
        let c = try #require(Self.cfg)
        let home = try TempDir.make(["h/": .folder])
        let s = try await Self.session(c, home: home.path("h").path)
        _ = await s.connect()
        _ = await s.trustAndConnect()
        await #expect(throws: SSHFailure(.noSuchFile, path: c.root + "/nope")) { try await s.list(RemotePath(c.root + "/nope")) }
        let dead = RemoteServer(user: c.server.user, host: c.server.host, port: 1)
        let dir = try ControlPathPolicy.directory(home: home.path("h").path, uid: UInt32(getuid()), facts: LocalSocketFS())
        let d = SFTPSession(server: dead, directory: dir, runner: ProcessSSHRunner(leadingArguments: ["-F", "/dev/null", "-i", c.key]))
        #expect(await d.connect() == .failed(.refused))
        await s.disconnect()
    }
}
