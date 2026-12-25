import Testing
import Foundation
@testable import KryCommanderCore

struct FakeSocketFS: SocketDirFS, @unchecked Sendable {   // test double, single test
    final class Box: @unchecked Sendable { var dirs: [String: DirFacts] = [:]; var created: [String] = []; var chmods: [String] = [] }
    let box = Box()
    func facts(_ path: String) -> DirFacts? { box.dirs[path] }
    func create(_ path: String, mode: UInt16) throws { box.dirs[path] = DirFacts(owner: 501, mode: mode); box.created.append(path) }
    func chmod(_ path: String, mode: UInt16) throws { box.dirs[path]?.mode = mode; box.chmods.append(path) }
}

@Suite struct V15SSHCommandTests {
    static let dir = "/Users/jan/.ssh/kc"
    static let common = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2",
                         "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=~/.ssh/known_hosts /Users/jan/.ssh/kc/known_hosts",
                         "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no", "-o", "ForwardAgent=no",
                         "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no", "-o", "ControlPath=/Users/jan/.ssh/kc/%C"]

    @Test("V15-AC-02 master argv with user and port, with an alias, with neither")
    func master() {
        let a = SSHCommand.master(RemoteServer(user: "jan", host: "nas.example.com", port: 2222), socketDir: Self.dir)
        #expect(a.executable == "/usr/bin/ssh" && a.stdin == nil)
        #expect(a.arguments == ["-f", "-N", "-o", "ControlMaster=auto", "-o", "ControlPersist=60"] + Self.common + ["-p", "2222", "--", "jan@nas.example.com"])
        let b = SSHCommand.master(RemoteServer(user: nil, host: "myalias", port: nil), socketDir: Self.dir)
        #expect(b.arguments == ["-f", "-N", "-o", "ControlMaster=auto", "-o", "ControlPersist=60"] + Self.common + ["--", "myalias"])
    }

    @Test("V15-AC-02 check, exit and the sftp batch")
    func others() {
        let s = RemoteServer(user: "jan", host: "nas.example.com", port: 2222)
        #expect(SSHCommand.check(s, socketDir: Self.dir).arguments == ["-O", "check"] + Self.common + ["-p", "2222", "--", "jan@nas.example.com"])
        #expect(SSHCommand.exit(s, socketDir: Self.dir).arguments == ["-O", "exit"] + Self.common + ["-p", "2222", "--", "jan@nas.example.com"])
        let b = SSHCommand.sftpBatch(s, socketDir: Self.dir, batch: "pwd\n")
        #expect(b.executable == "/usr/bin/sftp" && b.stdin == "pwd\n")
        #expect(b.arguments == ["-b", "-", "-o", "ControlMaster=no"] + Self.common + ["-P", "2222", "--", "jan@nas.example.com"])
        #expect(!b.arguments.contains("-f") && !b.arguments.contains("-N"))
    }

    @Test("V15-AC-02 environment adds LC_ALL=C only; no argv element is a shell")
    func env() {
        let s = RemoteServer(user: nil, host: "h", port: nil)
        for spec in [SSHCommand.master(s, socketDir: Self.dir), SSHCommand.check(s, socketDir: Self.dir), SSHCommand.sftpBatch(s, socketDir: Self.dir, batch: "")] {
            #expect(spec.environment == ["LC_ALL": "C"])
            #expect(!spec.arguments.contains { ["/bin/sh", "sh", "zsh", "/bin/zsh", "-c", "bash"].contains($0) })
            // `--` sits immediately before the destination, which is the last element
            #expect(spec.arguments[spec.arguments.count - 2] == "--" && spec.arguments.last == "h")
        }
        #expect(SSHCommand.environment["SSH_AUTH_SOCK"] == nil)   // the app's own environment is kept by the runner
    }

    @Test("V15-AC-03 ~/.ssh/kc when it fits, /tmp/kc-<uid> otherwise; the 104-byte socket limit holds")
    func policy() throws {
        let fs = FakeSocketFS()
        let short = try ControlPathPolicy.directory(home: "/Users/jan", uid: 501, facts: fs)
        #expect(short.path == "/Users/jan/.ssh/kc" && short.knownHosts == "/Users/jan/.ssh/kc/known_hosts")
        #expect(fs.box.created == ["/Users/jan/.ssh", "/Users/jan/.ssh/kc"] && fs.box.dirs["/Users/jan/.ssh/kc"]?.mode == 0o700)
        // boundary: 3 = "/.ssh/kc".count(8) → home of 3 + ... compute exactly
        let fit = "/" + String(repeating: "h", count: ControlPathPolicy.maxDirBytes - "/.ssh/kc".utf8.count - 1)
        #expect((fit + "/.ssh/kc").utf8.count == ControlPathPolicy.maxDirBytes)
        #expect(try ControlPathPolicy.directory(home: fit, uid: 501, facts: FakeSocketFS()).path == fit + "/.ssh/kc")
        let long = fit + "h"
        #expect(try ControlPathPolicy.directory(home: long, uid: 501, facts: FakeSocketFS()).path == "/tmp/kc-501")
        for d in [short.path, "/tmp/kc-501"] { #expect((d + "/" + String(repeating: "x", count: 40 + 17)).utf8.count <= 103) }
        #expect(ControlPathPolicy.maxDirBytes == 45)
    }

    @Test("V15-AC-03 wrong mode is fixed; a symlink, another owner or a failed fix is unsafeSocketDir")
    func policyFacts() throws {
        let p = "/Users/jan/.ssh/kc"
        let fs = FakeSocketFS(); fs.box.dirs["/Users/jan/.ssh"] = DirFacts(owner: 501, mode: 0o700); fs.box.dirs[p] = DirFacts(owner: 501, mode: 0o755)
        _ = try ControlPathPolicy.directory(home: "/Users/jan", uid: 501, facts: fs)
        #expect(fs.box.chmods == [p] && fs.box.dirs[p]?.mode == 0o700)
        let link = FakeSocketFS(); link.box.dirs[p] = DirFacts(isSymlink: true, owner: 501, mode: 0o700); link.box.dirs["/Users/jan/.ssh"] = DirFacts(owner: 501, mode: 0o700)
        #expect(throws: CoreError.unsafeSocketDir(p)) { try ControlPathPolicy.directory(home: "/Users/jan", uid: 501, facts: link) }
        let other = FakeSocketFS(); other.box.dirs[p] = DirFacts(owner: 0, mode: 0o700); other.box.dirs["/Users/jan/.ssh"] = DirFacts(owner: 501, mode: 0o700)
        #expect(throws: CoreError.unsafeSocketDir(p)) { try ControlPathPolicy.directory(home: "/Users/jan", uid: 501, facts: other) }
        struct StuckFS: SocketDirFS {
            func facts(_ path: String) -> DirFacts? { DirFacts(owner: 501, mode: 0o777) }
            func create(_ path: String, mode: UInt16) throws {}
            func chmod(_ path: String, mode: UInt16) throws {}   // does nothing: still wrong afterwards
        }
        #expect(throws: CoreError.unsafeSocketDir(p)) { try ControlPathPolicy.directory(home: "/Users/jan", uid: 501, facts: StuckFS()) }
    }
}

@Suite struct V15BatchTests {
    @Test("V15-AC-04 one line per command, arguments double-quoted")
    func lines() throws {
        #expect(try SFTPBatch.command(.pwd) == "pwd")
        #expect(try SFTPBatch.command(.ls("/srv/data")) == #"ls -lan "/srv/data""#)
        #expect(try SFTPBatch.command(.get(remote: "/srv/a.txt", local: "/tmp/s/a.txt")) == #"get "/srv/a.txt" "/tmp/s/a.txt""#)
        #expect(try SFTPBatch.command(.put(local: "/tmp/a.txt", remote: "/srv/.a.txt.kcpart")) == #"put "/tmp/a.txt" "/srv/.a.txt.kcpart""#)
        #expect(try SFTPBatch.command(.rename("/srv/a", "/srv/b")) == #"rename "/srv/a" "/srv/b""#)
        #expect(try SFTPBatch.command(.mkdir("/srv/d")) == #"mkdir "/srv/d""#)
        #expect(try SFTPBatch.command(.rm("/srv/f")) == #"rm "/srv/f""#)
        #expect(try SFTPBatch.command(.rmdir("/srv/d")) == #"rmdir "/srv/d""#)
        #expect(try SFTPBatch.script([.pwd, .mkdir("/x")]) == "pwd\nmkdir \"/x\"\n")
    }

    @Test("V15-AC-04 quote escapes backslash, double quote and the glob characters; a leading - is harmless")
    func quoting() throws {
        #expect(try SFTPBatch.quote(#"/d/a "b"*.txt"#) == #""/d/a \"b\"\*.txt""#)
        #expect(try SFTPBatch.quote("/d/-rf") == "\"/d/-rf\"")
        #expect(try SFTPBatch.quote("/d/[x]?") == #""/d/\[x\]\?""#)
        #expect(try SFTPBatch.quote("/d/žluť 😀.txt") == "\"/d/žluť 😀.txt\"")
        #expect(try SFTPBatch.quote("/d/it's $HOME `id` ; &") == "\"/d/it's $HOME `id` ; &\"")   // no shell: these mean nothing to sftp
        #expect(try SFTPBatch.quote("/d/back\\slash") == "\"/d/back\\\\\\\\slash\"")
        #expect(try SFTPBatch.quote("/d/ lead and trail ") == "\"/d/ lead and trail \"")
    }

    @Test("V15-AC-04 relative paths and unaddressable names are refused before anything is written")
    func refusals() {
        #expect(throws: CoreError.invalidRemotePath("rel/x")) { try SFTPBatch.quote("rel/x") }
        #expect(throws: CoreError.invalidRemotePath("-rf")) { try SFTPBatch.command(.rm("-rf")) }
        for bad in ["/d/a\nb", "/d/a\rb", "/d/a\0b"] {
            #expect(throws: CoreError.self) { try SFTPBatch.quote(bad) }
        }
        #expect(throws: CoreError.self) { try SFTPBatch.script([.mkdir("/ok"), .rm("/d/new\nline")]) }
    }

    @Test("V15-AC-04 the quoted word survives sftp's own tokenizer: a reference splitter reads back the same name")
    func roundTrip() throws {
        // makeargv-like: inside double quotes a backslash escapes the next character; then glob-unescape one more level.
        func unquote(_ q: String) -> String {
            var out = "", it = q.dropFirst().dropLast().makeIterator()
            var arg = ""
            while let c = it.next() { if c == "\\", let n = it.next() { arg.append(n) } else { arg.append(c) } }
            var g = arg.makeIterator()
            while let c = g.next() { if c == "\\", let n = g.next() { out.append(n) } else { out.append(c) } }
            return out
        }
        for name in ["a b", "a\"b", "*", "?", "[a]", "back\\slash", "tail\\", "\\\\", "-rf", "x\\*y"] {
            #expect(unquote(try SFTPBatch.quote("/d/" + name)) == "/d/" + name, "\(name)")
        }
    }
}
