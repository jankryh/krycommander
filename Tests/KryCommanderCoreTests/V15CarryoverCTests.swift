import Testing
import Foundation
@testable import KryCommanderCore

/// Review carry-overs from part B, closed before the part C work.
@Suite struct V15CarryoverCTests {
    @Test("runner timeout kills the whole process group: a wrapper's sleep ends too")
    func groupKill() async throws {
        let marker = "kc-grp-\(UUID().uuidString.prefix(8))"
        let spec = LaunchSpec(executable: "/bin/sh", arguments: ["-c", "sleep 30 # \(marker)\nwait"], environment: [:])
        let r = try await ProcessSSHRunner().run(spec, timeout: 1)
        #expect(r.timedOut)
        try await Task.sleep(nanoseconds: 300_000_000)
        let ps = Process(); ps.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); ps.arguments = ["-f", marker]
        let pipe = Pipe(); ps.standardOutput = pipe; try ps.run(); ps.waitUntilExit()
        #expect(ps.terminationStatus == 1, "no orphaned sleep may remain")
    }

    @Test("m3 trashPlan refuses when every kept member has vanished since the scan")
    func keptMemberGone() throws {
        let t = try TempDir.make(["a": .file("same"), "b": .file("same")])
        let g = try V15DuplicateTests.scan(t).groups
        _ = try g.trashPlan(marked: [t.path("b")], planner: Planner())
        #expect(throws: CoreError.wouldDeleteAllCopies("a")) {
            _ = try g.trashPlan(marked: [t.path("b")], planner: Planner(), exists: { $0 != t.path("a") })
        }
    }

    @Test("m6 entries with a '..' segment are skipped")
    func dotdot() throws {
        let s = try GitStatus.parse(["? ../x/y", "? ok/z"].joined(separator: "\0") + "\0")
        #expect(s.states(in: "") == ["ok": .untracked])
    }
}

/// Review C round 1: join publish on a file system without hard links, and the spawn fd leak.
@Suite struct V15ReviewCFixTests {
    static func run(_ t: TempDir, publish: FileJoin.Publish, journal: Journal? = nil) async throws -> JoinResult {
        await FileJoin.run(try V15JoinTests.joinPlan(t), provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: journal, chunkSize: 16 << 10, publish: publish)
    }
    static func noStaging(_ t: TempDir) -> Bool { !((try? FileManager.default.contentsOfDirectory(atPath: t.path("out").path)) ?? []).contains { $0.hasPrefix(".kcjoin-") } }

    @Test("B1 link refused with EPERM: the exclusive rename publishes the verified output, journal .created, no staging left")
    func renameFallback() async throws {
        let d = V15SplitTests.data(), t = try await V15JoinTests.splitDone(d), j = try Journal(directory: t.path("j"))
        let p = FileJoin.Publish(link: { _, _ in EPERM }, renameExclusive: FileJoin.Publish.system.renameExclusive)
        let r = try await Self.run(t, publish: p, journal: j)
        #expect(r.verdict == .verified && r.outcome.status == .completed)
        #expect(try Data(contentsOf: t.path("out/photo.zip")) == d && t.names("out") == ["photo.zip"])
        let rec = try #require(await j.records().first { $0.kind == .join })
        #expect(rec.effects.contains { if case .created(let u, _) = $0 { return u.lastPathComponent == "photo.zip" } else { return false } })
    }

    @Test("B1 the real publish falls back through the injected link failure; EEXIST is alreadyExists and the file is untouched")
    func exists() async throws {
        let t = try await V15JoinTests.splitDone()
        try Data("mine".utf8).write(to: t.path("out/photo.zip"))
        let plan = try FileJoin.plan(first: t.path("dst/photo.zip.001"), destination: t.path("out"), existing: [])   // same name: a race after planning
        let p = FileJoin.Publish(link: { _, _ in EPERM }, renameExclusive: FileJoin.Publish.system.renameExclusive)
        let r = await FileJoin.run(plan, provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: nil, publish: p)
        #expect(r.outcome.error == .alreadyExists(plan.output.path) && r.outcome.status == .failed)
        #expect(try String(contentsOf: t.path("out/photo.zip"), encoding: .utf8) == "mine" && Self.noStaging(t))
        let r2 = await FileJoin.run(plan, provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: nil, publish: FileJoin.Publish(link: { _, _ in EEXIST }, renameExclusive: { _, _ in 0 }))
        #expect(r2.outcome.error == .alreadyExists(plan.output.path) && Self.noStaging(t))
    }

    @Test("B1 neither link nor exclusive rename works: the localized publishUnsupported error, nothing published, no staging")
    func unsupported() async throws {
        let t = try await V15JoinTests.splitDone()
        let r = try await Self.run(t, publish: FileJoin.Publish(link: { _, _ in EPERM }, renameExclusive: { _, _ in ENOTSUP }))
        #expect(r.outcome.status == .failed && r.outcome.error == CoreError.publishUnsupported(t.path("out/photo.zip").path))
        #expect(t.names("out").isEmpty && Self.noStaging(t))
    }

    @Test("m2 a sums file with no entry for the name is sumsUnusable, not notVerified")
    func sums() async throws {
        let t = try await V15JoinTests.splitDone()
        try Data("deadbeef  other.bin\n".utf8).write(to: t.path("dst/photo.zip.sha256"))
        #expect(try await Self.run(t, publish: .system).verdict == .sumsUnusable)
    }

    @Test("B2 the child sees only fds 0, 1, 2 (+ ls's own dir fd), whatever the parent has open without CLOEXEC")
    func fdsClosed() async throws {
        let fd = open("/dev/null", O_RDONLY); defer { close(fd) }
        var f = fcntl(fd, F_GETFD); f &= ~FD_CLOEXEC; _ = fcntl(fd, F_SETFD, f)
        let r = try await ProcessSSHRunner().run(LaunchSpec(executable: "/bin/sh", arguments: ["-c", "ls /proc/self/fd"], environment: [:]), timeout: 10)
        let fds = Set(r.stdout.split(separator: "\n").compactMap { Int($0) })
        #expect(fds.isSubset(of: [0, 1, 2, 3]), "leaked: \(fds)")
    }

    @Test("B2 a backgrounded child does not keep the parent's pipe open")
    func pipeEOF() async throws {
        let pipe = Pipe()
        let r = try await ProcessSSHRunner().run(LaunchSpec(executable: "/bin/sh", arguments: ["-c", "sleep 4 >/dev/null 2>&1 &"], environment: [:]), timeout: 10)
        #expect(r.status == 0)
        try pipe.fileHandleForWriting.close()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { _ = try? pipe.fileHandleForReading.readToEnd(); done.signal() }
        #expect(done.wait(timeout: .now() + 1) == .success, "the child still holds the pipe's write end")
    }
}

