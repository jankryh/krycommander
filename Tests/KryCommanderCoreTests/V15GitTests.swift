import Testing
import Foundation
@testable import KryCommanderCore

struct FakeGitFacts: GitFacts {
    var dirs: Set<String> = [], files: [String: String] = [:], developer: String?
    func isDirectory(_ p: String) -> Bool { dirs.contains(p) }
    func isFile(_ p: String) -> Bool { files[p] != nil }
    func read(_ p: String) -> String? { files[p] }
    var developerDirectory: String? { developer }
}

final class StepClock: Clock, @unchecked Sendable {
    private let lock = NSLock(); private var t = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { lock.withLock { t } }
    func advance(_ s: TimeInterval) { lock.withLock { t += s } }
}

@Suite struct V15GitTests {
    static func z(_ records: [String]) -> String { records.joined(separator: "\0") + "\0" }
    static let h = "1 .M N... 100644 100644 100644 aaaa bbbb "

    @Test("V15-AC-21 headers, ordinary, rename with the original path after the NUL, copy, unmerged, untracked, ignored, submodule")
    func parse() throws {
        let out = Self.z([
            "# branch.oid 1a2b3c4d5e6f", "# branch.head main", "# branch.upstream origin/main", "# branch.ab +2 -1",
            Self.h + "a.txt",
            "1 A. N... 000000 100644 100644 0000 cccc new file.txt",
            "2 R. N... 100644 100644 100644 aaaa bbbb R100 renamed.txt", "old name.txt",
            "2 C. N... 100644 100644 100644 aaaa bbbb C75 copy.txt", "orig.txt",
            "u UU N... 100644 100644 100644 100644 aaaa bbbb cccc both.txt",
            "1 .M S.M. 160000 160000 160000 aaaa bbbb sub/module",
            "? untracked.txt", "! build/",
        ])
        let s = try GitStatus.parse(out)
        #expect(s.header == GitHeader(oid: "1a2b3c4d5e6f", head: "main", upstream: "origin/main", ahead: 2, behind: 1))
        #expect(s.entries.map(\.path) == ["a.txt", "new file.txt", "renamed.txt", "copy.txt", "both.txt", "sub/module", "untracked.txt", "build/"])
        #expect(s.entries.map(\.kind) == [.ordinary, .ordinary, .renamed, .copied, .unmerged, .ordinary, .untracked, .ignored])
        #expect(s.entries[2].origPath == "old name.txt" && s.entries[3].origPath == "orig.txt" && s.entries[0].origPath == nil)
        #expect(s.entries[5].isSubmodule && !s.entries[0].isSubmodule)
        #expect(s.entries.map(\.state) == [.modified, .added, .added, .added, .conflict, .modified, .untracked, .ignored])
    }

    @Test("V15-AC-21 names with spaces, a newline, Czech letters and a leading dash; XY mapping (conflict, added, type change, deleted)")
    func namesAndMapping() throws {
        let names = ["with space.txt", "line\nbreak.txt", "Příliš žluťoučký.txt", "-dash.txt"]
        let s = try GitStatus.parse(Self.z(names.map { Self.h + $0 }))
        #expect(s.entries.map(\.path) == names)
        func st(_ xy: String) -> GitFileState? { try? GitStatus.parse(Self.z(["1 \(xy) N... 100644 100644 100644 a b f"])).entries[0].state }
        for xy in ["AA", "DD", "UD", "AU"] { #expect(st(xy) == .conflict, "\(xy)") }
        for (xy, want) in [("A.", GitFileState.added), (".M", .modified), ("M.", .modified), (".T", .modified), ("MM", .modified), ("AM", .added)] { #expect(st(xy) == want, "\(xy)") }
    }

    @Test("V15-AC-21 a truncated or unknown record is CoreError.corruptStatus")
    func corrupt() throws {
        for bad in ["1 .M N... 100644 100644\0", "2 R. N... 100644 100644 100644 aaaa bbbb R100 new\0", "x what\0", "# branch.ab +x -y\0", "?\0", "u UU N... 1 2 3 4 a b c\0"] {
            #expect(throws: CoreError.self, "\(bad)") { try GitStatus.parse(bad) }
        }
        #expect(try GitStatus.parse("").entries.isEmpty)
    }

    @Test("V15-AC-22 states per name: priority, deleted file marks its folder, ignored folders, prefix filter")
    func states() throws {
        let s = try GitStatus.parse(Self.z([
            Self.h + "top.txt", "? docs/new.md", "1 .D N... 100644 100644 000000 a b sub/gone.txt", "? sub/x",
            "u UU N... 1 2 3 4 a b c mix/c.txt", Self.h + "mix/m.txt", "! build/", "! only/a.o", "! only/b.o",
            Self.h + "other/outside.txt", "? sub2/deep/er/n.txt", "1 A. N... 0 1 1 a b added/a.txt", "? added/u.txt",
        ]))
        let r = s.states(in: "")
        #expect(r["top.txt"] == .modified && r["docs"] == .untracked && r["sub"] == .modified && r["mix"] == .conflict)
        #expect(r["build"] == .ignored && r["sub2"] == .untracked && r["added"] == .added)
        #expect(r["only"] == .ignored)
        let mixed = try GitStatus.parse(Self.z(["! m/a.o", "? m/new.txt"]))
        #expect(mixed.states(in: "") == ["m": .untracked], "a non-ignored item wins over ignored ones")
        #expect(s.states(in: "sub/") == ["gone.txt": .modified, "x": .untracked])
        #expect(s.states(in: "other/") == ["outside.txt": .modified])
        #expect(GitStatus.states(in: s, prefix: "nope/").isEmpty)
        let allIgnored = try GitStatus.parse(Self.z(["! only/a.o", "! only/b.o"]))
        #expect(allIgnored.states(in: "") == ["only": .ignored])
    }

    @Test("V15-AC-23 repo detection: .git folder, gitdir file (relative and absolute), parent, none")
    func repo() {
        var f = FakeGitFacts(dirs: ["/r/.git"], files: ["/w/.git": "gitdir: ../main/.git/worktrees/w\n", "/s/.git": "gitdir: /abs/mod\n"])
        #expect(GitRepo.find(from: URL(fileURLWithPath: "/r/a/b"), facts: f) == GitRepo(root: "/r", gitDir: "/r/.git"))
        #expect(GitRepo.find(from: URL(fileURLWithPath: "/w/x"), facts: f) == GitRepo(root: "/w", gitDir: "/main/.git/worktrees/w"))
        #expect(GitRepo.find(from: URL(fileURLWithPath: "/s"), facts: f)?.gitDir == "/abs/mod")
        #expect(GitRepo.find(from: URL(fileURLWithPath: "/elsewhere/x"), facts: f) == nil)
        f.files["/bad/.git"] = "garbage"
        #expect(GitRepo.find(from: URL(fileURLWithPath: "/bad"), facts: f) == nil)
    }

    @Test("V15-AC-23 exact argv and environment; read-only options; the folder is data after -C, never a shell string")
    func argv() {
        let spec = GitCommand.status(folder: URL(fileURLWithPath: "/r/my folder; rm -rf"), git: "/g/git")
        #expect(spec.executable == "/g/git")
        #expect(spec.arguments == ["-C", "/r/my folder; rm -rf", "--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain=v2", "-z",
                                   "--branch", "--untracked-files=normal", "--ignored=traditional", "--ignore-submodules=dirty", "--", "."])
        let f = GitCommand.status(folder: URL(fileURLWithPath: "/r"), git: "/g/git", filters: ["filter.x.clean", "filter.lfs.process"])
        #expect(f.arguments == ["-C", "/r", "--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain=v2", "-z",
                                "--branch", "--untracked-files=normal", "--ignored=traditional", "--ignore-submodules=dirty", "--", "."])
        let eq = GitCommand.status(folder: URL(fileURLWithPath: "/r"), git: "/g/git", filters: ["filter.x.clean", "filter.a=b.clean"])
        #expect(eq.arguments == f.arguments && !eq.arguments.contains { $0.contains("filter.") })
        #expect(eq.environment == ["LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_COUNT": "2",
                                   "GIT_CONFIG_KEY_0": "filter.x.clean", "GIT_CONFIG_VALUE_0": "", "GIT_CONFIG_KEY_1": "filter.a=b.clean", "GIT_CONFIG_VALUE_1": ""])
        #expect(GitCommand.filters(folder: URL(fileURLWithPath: "/r"), git: "/g/git").arguments == ["-C", "/r", "config", "-z", "--name-only", "--get-regexp", #"^filter\..*\.(clean|smudge|process)$"#])
        #expect(GitCommand.parseFilters("filter.x.clean\0filter.y.smudge\0") == ["filter.x.clean", "filter.y.smudge"] && GitCommand.parseFilters("").isEmpty)
        #expect(spec.environment == ["LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"])
        #expect(GitCommand.prefix(folder: URL(fileURLWithPath: "/r"), git: "/g/git").arguments == ["-C", "/r", "rev-parse", "--show-prefix"])
        let writes: Set<String> = ["add", "commit", "checkout", "reset", "push", "pull", "stash", "clean", "rm", "mv", "restore", "switch", "fetch"]
        #expect(Set(spec.arguments).isDisjoint(with: writes))
    }

    @Test("V15-AC-23 locator: CLT git, then Homebrew, else nil; /usr/bin/git is never chosen without developer tools")
    func locator() {
        let clt = "/Library/Developer/CommandLineTools"
        #expect(GitLocator.resolve(FakeGitFacts(dirs: [clt], files: [clt + "/usr/bin/git": "", "/usr/bin/git": "", "/opt/homebrew/bin/git": ""], developer: clt)) == clt + "/usr/bin/git")
        #expect(GitLocator.resolve(FakeGitFacts(files: ["/usr/bin/git": "", "/opt/homebrew/bin/git": ""], developer: nil)) == "/opt/homebrew/bin/git")
        #expect(GitLocator.resolve(FakeGitFacts(files: ["/usr/local/bin/git": ""], developer: nil)) == "/usr/local/bin/git")
        #expect(GitLocator.resolve(FakeGitFacts(files: ["/usr/bin/git": ""], developer: nil)) == nil)
        #expect(GitLocator.resolve(FakeGitFacts(files: ["/usr/bin/git": ""], developer: "/gone")) == nil)
    }

    final class GitRunner: SSHProcessRunner, @unchecked Sendable {
        private let lock = NSLock()
        var calls = 0, active = 0, maxActive = 0, hang = false, filters = [String](), statusArgs = [String](), statusEnv = [String: String]()
        var out = "# branch.oid abc\0# branch.head main\0? a\0"
        func run(_ spec: LaunchSpec, timeout: TimeInterval?) async throws -> ProcessResult {
            lock.withLock { if spec.arguments.contains("status") { calls += 1; statusArgs = spec.arguments; statusEnv = spec.environment }; active += 1; maxActive = max(maxActive, active) }
            defer { lock.withLock { active -= 1 } }
            try await Task.sleep(nanoseconds: 20_000_000)     // lets a second caller arrive while this one runs
            if hang { return ProcessResult(status: -1, timedOut: true) }
            if spec.arguments.contains("config") { return ProcessResult(status: filters.isEmpty ? 1 : 0, stdout: filters.map { $0 + "\0" }.joined()) }
            return ProcessResult(status: 0, stdout: spec.arguments.contains("status") ? out : "sub/\n")
        }
    }

    @Test("V15-AC-24 cache: per folder, invalidate(folder:) / invalidate(repo:), 2 s coalescing, no concurrent run, timeout, network volume, no git")
    func cache() async {
        let facts = FakeGitFacts(dirs: ["/r/.git"])
        let a = URL(fileURLWithPath: "/r/a"), b = URL(fileURLWithPath: "/r/b")
        let runner = GitRunner(), clock = StepClock()
        let c = GitStatusCache(git: "/g/git", runner: runner, clock: clock, facts: facts)
        guard case .status(let s, let prefix) = await c.state(for: a) else { Issue.record("no status"); return }
        #expect(s.entries.count == 1 && prefix == "sub/" && runner.calls == 1)
        _ = await c.state(for: a); #expect(runner.calls == 1, "cached")
        _ = await c.state(for: b); #expect(runner.calls == 2, "per folder")
        await c.invalidate(folder: a); _ = await c.state(for: a)
        #expect(runner.calls == 2, "an event inside the 2 s window is coalesced: still the cached answer")
        clock.advance(2.5); _ = await c.state(for: a)
        #expect(runner.calls == 3, "stale and past the interval: one run")
        _ = await c.state(for: a); #expect(runner.calls == 3, "fresh again")
        await c.invalidate(repo: "/r"); clock.advance(3); _ = await c.state(for: a); _ = await c.state(for: b)
        #expect(runner.calls == 5)
        // never two runs for one folder at once
        clock.advance(3); await c.invalidate(repo: "/r")
        async let x = c.state(for: a), y = c.state(for: a), z = c.state(for: a)
        _ = await (x, y, z)
        #expect(runner.calls == 6 && runner.maxActive == 1)
        // timeout and off states
        // the cache neutralises every filter the repository defines before it runs status (exit 1 = none)
        let fr = GitRunner(); fr.filters = ["filter.x.clean", "filter.y.smudge"]
        _ = await GitStatusCache(git: "/g/git", runner: fr, clock: clock, facts: facts).state(for: a)
        #expect(fr.statusArgs == GitCommand.status(folder: a, git: "/g/git", filters: fr.filters).arguments && fr.statusEnv["GIT_CONFIG_KEY_1"] == "filter.y.smudge" && fr.statusEnv["GIT_CONFIG_VALUE_1"] == "")
        #expect(!runner.statusArgs.contains { $0.hasPrefix("filter.") } && runner.statusEnv["GIT_CONFIG_COUNT"] == nil)
        let slow = GitRunner(); slow.hang = true
        #expect(await GitStatusCache(git: "/g/git", runner: slow, clock: clock, facts: facts).state(for: a) == .timedOut)
        let net = GitRunner()
        #expect(await GitStatusCache(git: "/g/git", runner: net, clock: clock, facts: facts, isNetworkVolume: { _ in true }).state(for: a) == .off && net.calls == 0)
        #expect(await GitStatusCache(git: nil, runner: net, clock: clock, facts: facts).state(for: a) == .off)
        #expect(await GitStatusCache(git: "/g/git", runner: net, clock: clock, facts: FakeGitFacts()).state(for: a) == .off && net.calls == 0)
        let broken = GitRunner(); broken.out = "garbage\0"
        #expect(await GitStatusCache(git: "/g/git", runner: broken, clock: clock, facts: facts).state(for: a) == .off)
    }

    @Test("V15-AC-25 branch label: name, ahead/behind with zero parts omitted, detached short SHA, no commits")
    func label() {
        #expect(GitStatus.branchLabel(GitHeader(oid: "abc", head: "main")) == "main")
        #expect(GitStatus.branchLabel(GitHeader(oid: "abc", head: "main", ahead: 2, behind: 1)) == "main ↑2 ↓1")
        #expect(GitStatus.branchLabel(GitHeader(oid: "abc", head: "main", ahead: 2)) == "main ↑2")
        #expect(GitStatus.branchLabel(GitHeader(oid: "abc", head: "main", behind: 3)) == "main ↓3")
        #expect(GitStatus.branchLabel(GitHeader(oid: "1a2b3c4d5e6f7", head: "(detached)")) == "(detached) 1a2b3c4")
        #expect(GitStatus.branchLabel(GitHeader(oid: "(initial)", head: "main")) == "main (no commits)")
    }
}

/// Opt-in: a real `git` (`KC_GIT_PROBE=1`, `git` on PATH) builds a repository with every kind of record and the parser reads the real output.
@Suite(.serialized) struct V15GitProbeTests {
    static func git(_ dir: String, _ args: String...) throws -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "protocol.file.allow=always"] + args
        let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
        try p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    @Test("V15-AC-21 real git round trip: rename, hostile names, conflict, ignored folder, submodule, untracked", .enabled(if: ProcessInfo.processInfo.environment["KC_GIT_PROBE"] != nil))
    func realGit() throws {
        let t = try TempDir.make(), r = t.url.appendingPathComponent("repo").path, sm = t.url.appendingPathComponent("lib").path
        for d in [r, sm] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true); _ = try Self.git(d, "init", "-q", "-b", "main") }
        func w(_ d: String, _ n: String, _ c: String) throws { try c.write(toFile: d + "/" + n, atomically: true, encoding: .utf8) }
        try w(sm, "l.txt", "l"); _ = try Self.git(sm, "add", "."); _ = try Self.git(sm, "commit", "-qm", "l")
        try w(r, "old name.txt", String(repeating: "content\n", count: 20)); try w(r, "keep.txt", "k"); try w(r, "mod.txt", "m"); try w(r, "c.txt", "base\n")
        try w(r, ".gitignore", "build/\n")
        _ = try Self.git(r, "add", "."); _ = try Self.git(r, "commit", "-qm", "one")
        _ = try Self.git(r, "submodule", "add", "-q", sm, "mod")
        _ = try Self.git(r, "commit", "-qm", "sub")
        _ = try Self.git(r, "checkout", "-q", "-b", "other"); try w(r, "c.txt", "other\n"); _ = try Self.git(r, "commit", "-qam", "o")
        _ = try Self.git(r, "checkout", "-q", "main"); try w(r, "c.txt", "main\n"); _ = try Self.git(r, "commit", "-qam", "m")
        _ = try Self.git(r, "merge", "other")       // conflict, status 1 is fine
        try w(r, "c.txt", "resolved\n")             // keep it unmerged: not added
        _ = try Self.git(r, "mv", "old name.txt", "new name.txt")
        try w(r, "mod.txt", "changed"); try w(r + "/mod", "dirty.txt", "d")     // an untracked file inside the submodule lists it as `.M S..U`
        try w(r, "line\nbreak.txt", "n"); try w(r, "Příliš.txt", "p")
        try FileManager.default.createDirectory(atPath: r + "/build", withIntermediateDirectories: true); try w(r, "build/o.o", "o")
        let out = try Self.git(r, "status", "--porcelain=v2", "-z", "--branch", "--untracked-files=normal", "--ignored=traditional")
        let s = try GitStatus.parse(out)
        let by = Dictionary(s.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(s.header.head == "main")
        #expect(by["new name.txt"]?.kind == .renamed && by["new name.txt"]?.origPath == "old name.txt")
        #expect(by["c.txt"]?.kind == .unmerged && by["c.txt"]?.state == .conflict)
        #expect(by["mod.txt"]?.state == .modified)
        #expect(by["line\nbreak.txt"]?.state == .untracked && by["Příliš.txt"]?.state == .untracked)
        #expect(by["build/"]?.state == .ignored)
        #expect(by["mod"]?.isSubmodule == true)
        #expect(s.states(in: "")["build"] == .ignored)
    }

    @Test("V15-AC-23 a repository clean filter (top level and inside a submodule) never runs during the app's status", .enabled(if: ProcessInfo.processInfo.environment["KC_GIT_PROBE"] != nil))
    func filtersNeverRun() async throws {
        let t = try TempDir.make(), r = t.url.appendingPathComponent("repo").path, sm = t.url.appendingPathComponent("lib").path
        for d in [r, sm] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true); _ = try Self.git(d, "init", "-q", "-b", "main") }
        func w(_ d: String, _ n: String, _ c: String) throws { try c.write(toFile: d + "/" + n, atomically: true, encoding: .utf8) }
        try w(sm, "l.txt", "l"); try w(sm, ".gitattributes", "*.txt filter=x\n"); _ = try Self.git(sm, "add", "."); _ = try Self.git(sm, "commit", "-qm", "l")
        try w(r, "a.txt", "a"); try w(r, "b.md", "b"); try w(r, ".gitattributes", "*.txt filter=x\n*.md filter=a=b\n"); _ = try Self.git(r, "add", "."); _ = try Self.git(r, "commit", "-qm", "one")
        _ = try Self.git(r, "submodule", "add", "-q", sm, "mod"); _ = try Self.git(r, "commit", "-qm", "sub")
        let eqm = t.url.appendingPathComponent("PWNED-eq").path
        let top = t.url.appendingPathComponent("PWNED-top").path, inSub = t.url.appendingPathComponent("PWNED-sub").path
        _ = try Self.git(r, "config", "filter.x.clean", "sh -c 'touch \(top); cat'")
        _ = try Self.git(r, "config", "filter.a=b.clean", "sh -c 'touch \(eqm); cat'")     // a name with '=' (git splits -c at the first one)
        _ = try Self.git(r + "/mod", "config", "filter.x.clean", "sh -c 'touch \(inSub); cat'")
        // touch mtimes so git must look at the content (that is what runs a clean filter)
        let future = Date().addingTimeInterval(60)
        for f in [r + "/a.txt", r + "/b.md", r + "/mod/l.txt"] { try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: f) }
        // control: the unprotected argv does run the filter, so the test below can fail
        _ = try Self.git(r, "status", "--porcelain=v2", "--ignore-submodules=none")     // control run
        #expect(FileManager.default.fileExists(atPath: top) && FileManager.default.fileExists(atPath: eqm), "control: without the neutralised filters the repository command does run")
        try? FileManager.default.removeItem(atPath: top); try? FileManager.default.removeItem(atPath: eqm); try? FileManager.default.removeItem(atPath: inSub)
        for f in [r + "/a.txt", r + "/b.md", r + "/mod/l.txt"] { try FileManager.default.setAttributes([.modificationDate: future.addingTimeInterval(60)], ofItemAtPath: f) }
        let runner = ProcessSSHRunner(), url = URL(fileURLWithPath: r)
        let gitPath = try #require(["/usr/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git"].first { FileManager.default.isExecutableFile(atPath: $0) })
        let f = try await runner.run(GitCommand.filters(folder: url, git: gitPath), timeout: 5)
        #expect(f.status == 0 && Set(GitCommand.parseFilters(f.stdout)) == ["filter.x.clean", "filter.a=b.clean"])
        let s = try await runner.run(GitCommand.status(folder: url, git: gitPath, filters: GitCommand.parseFilters(f.stdout)), timeout: 10)
        #expect(s.status == 0)
        #expect(!FileManager.default.fileExists(atPath: top) && !FileManager.default.fileExists(atPath: eqm) && !FileManager.default.fileExists(atPath: inSub), "no repository command ran")
        let parsed = try GitStatus.parse(s.stdout)
        #expect(parsed.header.head == "main" && parsed.entries.isEmpty || parsed.entries.allSatisfy { $0.isSubmodule })
    }
}
