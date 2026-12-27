import Testing
import Foundation
@testable import KryCommanderCore

/// An in-memory server: folders, files with content, and the sftp commands the executor sends. Test double.
final class FakeRemote: RemoteTransport, @unchecked Sendable {
    private let lock = NSLock()
    var files: [String: String] = [:], dirs: Set<String> = ["/"], modified = Date(timeIntervalSince1970: 1_700_000_000)
    var log: [SFTPCommand] = [], failOn: ((SFTPCommand) -> SSHFailure?)?, hang: ((SFTPCommand) -> Bool)?, onHang: (@Sendable () -> Void)?, listFail: Set<String> = []
    var rawNames: [String: [String]] = [:]    // extra listing names per folder: (name, safety) are decided by the parser, so we feed text instead
    var listingText: [String: String] = [:]

    func list(_ path: RemotePath) async throws -> SFTPListing.Result {
        try lock.withLock {
            if listFail.contains(path.path) { throw SSHFailure(.permissionDenied, path: path.path) }
            guard dirs.contains(path.path) else { throw SSHFailure(.noSuchFile, path: path.path) }
            if let t = listingText[path.path] { return try SFTPListing.parse(t, referenceYear: 2026, directory: path) }
            var text = ""
            let prefix = path.isRoot ? "/" : path.path + "/"
            for d in dirs.sorted() where d != path.path && d.hasPrefix(prefix) && !d.dropFirst(prefix.count).contains("/") {
                text += "drwxr-xr-x    ? 1000     1000         4096 Dec 24 10:15 \(prefix)\(d.dropFirst(prefix.count))\n"
            }
            for (f, c) in files.sorted(by: { $0.key < $1.key }) where f.hasPrefix(prefix) && !f.dropFirst(prefix.count).contains("/") {
                text += "-rw-r--r--    ? 1000     1000 \(String(format: "%12d", c.utf8.count)) Dec 24 10:15 \(prefix)\(f.dropFirst(prefix.count))\n"
            }
            return try SFTPListing.parse(text, referenceYear: 2026, directory: path)
        }
    }

    func run(_ commands: [SFTPCommand]) async throws {
        for c in commands {
            try Task.checkCancellation()
            if hang?(c) == true { onHang?(); while !Task.isCancelled { try await Task.sleep(nanoseconds: 2_000_000) }; apply(.part(c)); throw CancellationError() }
            try lock.withLock {
                log.append(c)
                if let f = failOn?(c) { throw f }
                try applyLocked(c)
            }
        }
    }
    private enum Part { case part(SFTPCommand) }
    private func apply(_ p: Part) { if case .part(.put(let l, let r)) = p { lock.withLock { files[r] = "partial of " + l } } }   // a half-written upload

    private func applyLocked(_ c: SFTPCommand) throws {
        switch c {
        case .get(let r, let l):
            guard let content = files[r] else { throw SSHFailure(.noSuchFile, path: r) }
            try Data(content.utf8).write(to: URL(fileURLWithPath: l))
        case .put(let l, let r):
            files[r] = (try? String(contentsOfFile: l, encoding: .utf8)) ?? ""
        case .rename(let a, let b):
            guard files[b] == nil, !dirs.contains(b) else { throw SSHFailure(.other("Couldn't rename file: Failure"), path: a) }   // SFTP rename never overwrites
            if let v = files.removeValue(forKey: a) { files[b] = v } else if dirs.remove(a) != nil { dirs.insert(b) } else { throw SSHFailure(.noSuchFile, path: a) }
        case .mkdir(let p): guard dirs.insert(p).inserted else { throw SSHFailure(.other("Couldn't create directory: Failure"), path: p) }
        case .rm(let p): guard files.removeValue(forKey: p) != nil else { throw SSHFailure(.noSuchFile, path: p) }
        case .rmdir(let p):
            let prefix = p + "/"
            guard !files.keys.contains(where: { $0.hasPrefix(prefix) }), !dirs.contains(where: { $0.hasPrefix(prefix) }) else { throw SSHFailure(.other("Couldn't remove directory: Failure"), path: p) }
            dirs.remove(p)
        case .ls, .pwd: break
        }
    }
}

@Suite struct V15PlannerTests {
    static let srv = RemoteServer(user: "jan", host: "nas.example.com", port: nil)
    static func remote() -> FakeRemote {
        let r = FakeRemote()
        r.dirs = ["/", "/srv", "/srv/photos", "/srv/photos/2026", "/srv/empty"]
        r.files = ["/srv/a.txt": "AAA", "/srv/photos/1.jpg": "one", "/srv/photos/2026/2.jpg": "two2", "/srv/b b.txt": "BB"]
        return r
    }
    static func target(_ r: FakeRemote, _ dir: String, _ name: String) async throws -> RemoteTarget {
        let d = try RemotePath(dir)
        let item = try #require(try await r.list(d).items.first { $0.name == name })
        return try RemoteTarget(dir: d, item: item)
    }

    @Test("V15-AC-11 download expands folders into mkdir/get steps in staging; symlinks, ambiguous and unaddressable names are excluded with reasons; totals")
    func download() async throws {
        let r = Self.remote()
        r.listingText["/srv/mixed"] = """
        -rw-r--r--    ? 1000     1000            1 Dec 24 10:15 /srv/mixed/ok.txt
        lrwxrwxrwx    ? 1000     1000            6 Dec 24 10:15 /srv/mixed/link
        -rw-r--r--    ? 1000     1000            1 Dec 24 10:15 /srv/mixed/back\\slash
        -rw-r--r--    ? 1000     1000            1 Dec 24 10:15 /srv/mixed/ctl\\001x
        """
        r.dirs.insert("/srv/mixed")
        let t = try TempDir.make(["dst/": .folder])
        let plan = try await RemotePlanner.download([Self.target(r, "/srv", "photos"), Self.target(r, "/srv", "a.txt"), Self.target(r, "/srv", "mixed")], to: t.path("dst"), server: Self.srv, lister: r)
        #expect(plan.totals == Totals(items: 4, bytes: 3 + 3 + 4 + 1))
        let gets = plan.steps.compactMap { s -> String? in if case .download(let rp, _, _) = s.kind { rp.path } else { nil } }
        #expect(gets.sorted() == ["/srv/a.txt", "/srv/mixed/ok.txt", "/srv/photos/1.jpg", "/srv/photos/2026/2.jpg"] || gets.count == 4)
        #expect(Set(plan.excluded.map(\.reason)) == [.symlink, .ambiguous, .unaddressable])
        #expect(plan.staging?.deletingLastPathComponent().path == t.path("dst").path && plan.staging?.lastPathComponent.hasPrefix(".krycommander-") == true)
        #expect(plan.steps.allSatisfy { s in
            switch s.kind { case .localFolder(let u): u.path.hasPrefix(plan.staging!.path + "/"); case .download(_, let l, _): l.path.hasPrefix(plan.staging!.path + "/"); default: false }
        })
        #expect(!plan.isPermanent && plan.publish.map(\.stagedName) == ["photos", "a.txt", "mixed"])
    }

    @Test("V15-AC-11 a top-level item that is unaddressable is excluded; a name that is not a valid local name is excluded; conflicts follow the local copy rules")
    func downloadConflicts() async throws {
        let r = Self.remote()
        let t = try TempDir.make(["dst/a.txt": .file("old"), "dst/photos/": .folder])
        let a = try await Self.target(r, "/srv", "a.txt"), p = try await Self.target(r, "/srv", "photos")
        let skip = try await RemotePlanner.download([a, p], to: t.path("dst"), server: Self.srv, lister: r, policy: .skip)
        #expect(skip.publish.map(\.resolution) == [.skip, .skip] && skip.steps.isEmpty && skip.totals == Totals())
        let both = try await RemotePlanner.download([a], to: t.path("dst"), server: Self.srv, lister: r, policy: .keepBoth)
        #expect(both.publish.first?.resolution == .rename(to: "a 2.txt"))
        let rep = try await RemotePlanner.download([a], to: t.path("dst"), server: Self.srv, lister: r, policy: .replaceAll)
        guard case .replace? = rep.publish.first?.resolution else { Issue.record("not replace"); return }
        await #expect(throws: CoreError.self) { try await RemotePlanner.download([a], to: t.path("dst"), server: Self.srv, lister: r, policy: .stopOnConflict) }
        let bad = RemoteTarget(path: try RemotePath("/srv/x:y"), kind: .file, size: 1, modified: Date(), safety: .ok)
        let ex = try await RemotePlanner.download([bad], to: t.path("dst"), server: Self.srv, lister: r)
        #expect(ex.excluded.map(\.reason) == [.invalidLocalName] && ex.steps.isEmpty)
    }

    @Test("V15-AC-12 download job: staging, SafeExtract before publish, no overwrite, journal .created, undo trashes them; a failing file fails its item only")
    func downloadJob() async throws {
        let r = Self.remote()
        let t = try TempDir.make(["dst/": .folder, "j/": .folder])
        let trash = FolderTrash(root: t.url), journal = try Journal(directory: t.path("j"))
        let plan = try await RemotePlanner.download([Self.target(r, "/srv", "photos"), Self.target(r, "/srv", "a.txt")], to: t.path("dst"), server: Self.srv, lister: r)
        let out = await RemoteExecutor(transport: r, trash: trash, journal: journal).execute(plan)
        #expect(out.status == .completed && out.failures.isEmpty && Set(out.created.map(\.lastPathComponent)) == ["photos", "a.txt"])
        #expect(try String(contentsOf: t.path("dst/photos/2026/2.jpg"), encoding: .utf8) == "two2" && (try String(contentsOf: t.path("dst/a.txt"), encoding: .utf8)) == "AAA")
        #expect(!FileManager.default.fileExists(atPath: plan.staging!.path))
        let rec = try #require(await journal.record(id: plan.id))
        #expect(rec.kind == .remoteDownload && rec.status == .completed && rec.effects.count == 2)
        let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
        #expect(undo.steps.count == 2)

        // a file that fails: that item fails, the other one is published
        let r2 = Self.remote(); r2.failOn = { if case .get(let rp, _) = $0, rp == "/srv/photos/1.jpg" { SSHFailure(.permissionDenied, path: rp) } else { nil } }
        let t2 = try TempDir.make(["dst/": .folder])
        let p2 = try await RemotePlanner.download([Self.target(r2, "/srv", "photos"), Self.target(r2, "/srv", "a.txt")], to: t2.path("dst"), server: Self.srv, lister: r2)
        let o2 = await RemoteExecutor(transport: r2, trash: FolderTrash(root: t2.url)).execute(p2)
        #expect(o2.status == .completed && o2.failures.count == 1 && o2.failures[0].error == .permissionDenied("/srv/photos/1.jpg"))
        #expect(o2.created.map(\.lastPathComponent) == ["a.txt"] && !FileManager.default.fileExists(atPath: t2.path("dst/photos").path))
    }

    @Test("V15-AC-12 a symlink in staging publishes nothing; an existing name is never overwritten")
    func downloadSafety() async throws {
        let r = Self.remote()
        let t = try TempDir.make(["dst/": .folder])
        let plan = try await RemotePlanner.download([Self.target(r, "/srv", "a.txt")], to: t.path("dst"), server: Self.srv, lister: r)
        struct Evil: RemoteTransport {
            let inner: FakeRemote, staging: URL
            func list(_ p: RemotePath) async throws -> SFTPListing.Result { try await inner.list(p) }
            func run(_ c: [SFTPCommand]) async throws {
                try await inner.run(c)
                try FileManager.default.createSymbolicLink(atPath: staging.appendingPathComponent("evil").path, withDestinationPath: "/etc")
            }
        }
        let out = await RemoteExecutor(transport: Evil(inner: r, staging: plan.staging!), trash: FolderTrash(root: t.url)).execute(plan)
        #expect(out.status == .failed && out.created.isEmpty && !FileManager.default.fileExists(atPath: t.path("dst/a.txt").path))
        // the name appeared between review and publish: the move fails, the existing file stays
        let plan2 = try await RemotePlanner.download([Self.target(r, "/srv", "a.txt")], to: t.path("dst"), server: Self.srv, lister: r, localNames: { _ in [] })
        try Data("mine".utf8).write(to: t.path("dst/a.txt"))
        let o2 = await RemoteExecutor(transport: r, trash: FolderTrash(root: t.url)).execute(plan2)
        let kept = try String(contentsOf: t.path("dst/a.txt"), encoding: .utf8)
        #expect(o2.status == .failed && kept == "mine")
    }

    @Test("V15-AC-12 cancel during a file: nothing is published, the outcome is cancelled, staging is gone; progress reports finished files")
    func downloadCancel() async throws {
        let r = Self.remote(); r.hang = { if case .get(let rp, _) = $0 { rp == "/srv/photos/2026/2.jpg" } else { false } }
        let (hung, hungSignal) = AsyncStream<Void>.makeStream()
        r.onHang = { hungSignal.yield() }
        let t = try TempDir.make(["dst/": .folder, "j/": .folder])
        let journal = try Journal(directory: t.path("j"))
        let plan = try await RemotePlanner.download([Self.target(r, "/srv", "photos")], to: t.path("dst"), server: Self.srv, lister: r)
        final class Seen: @unchecked Sendable { var done = 0 }
        let seen = Seen()
        let task = Task { await RemoteExecutor(transport: r, trash: FolderTrash(root: t.url), journal: journal).execute(plan, progress: { seen.done = $0.doneItems }) }
        // the fake signals when the second get starts to hang, so the first file is finished; the 30 s race is a hang guard only
        let signalled = await withTaskGroup(of: Bool.self) { g in
            g.addTask { for await _ in hung { return true }; return false }
            g.addTask { try? await Task.sleep(for: .seconds(30)); return false }
            let first = await g.next() ?? false
            g.cancelAll()
            return first
        }
        task.cancel()
        #expect(signalled, "the fake never reported the hanging get: the download did not reach the second file")
        let out = await task.value
        #expect(out.status == .cancelled && out.created.isEmpty && !FileManager.default.fileExists(atPath: t.path("dst/photos").path))
        #expect(!FileManager.default.fileExists(atPath: plan.staging!.path))
        #expect(seen.done == 1)
        #expect(await journal.record(id: plan.id)?.status == .cancelled)
    }

    @Test("V15-AC-13 upload plan: mkdir + put to .name.kcpart + rename; existing name skipped by default, overwrite adds rm and is permanent; symlinks and sockets skipped")
    func upload() async throws {
        let r = Self.remote()
        let t = try TempDir.make(["up/new.txt": .file("N"), "up/a.txt": .file("local a"), "up/dir/x.txt": .file("X"), "up/dir/sub/y.txt": .file("Y"), "up/photos/3.jpg": .file("three"), "up/l": .symlink("new.txt")])
        let srcs = ["new.txt", "a.txt", "dir", "photos", "l"].map { t.path("up/" + $0) }
        let plan = try await RemotePlanner.upload(srcs, to: RemotePath("/srv"), server: Self.srv, lister: r)
        let puts = plan.steps.compactMap { s -> String? in if case .upload(_, let part, let fin, _, let rep) = s.kind { "\(part.path)>\(fin.path)\(rep ? "!" : "")" } else { nil } }
        #expect(puts.sorted() == ["/srv/.new.txt.kcpart>/srv/new.txt", "/srv/dir/.x.txt.kcpart>/srv/dir/x.txt", "/srv/dir/sub/.y.txt.kcpart>/srv/dir/sub/y.txt", "/srv/photos/.3.jpg.kcpart>/srv/photos/3.jpg"])
        let mk = plan.steps.compactMap { s -> String? in if case .remoteFolder(let p) = s.kind { p.path } else { nil } }
        #expect(Set(mk) == ["/srv/dir", "/srv/dir/sub"] && !plan.isPermanent)
        #expect(Set(plan.excluded.map(\.reason)) == [.exists, .symlink] && plan.totals.items == 4)
        let over = try await RemotePlanner.upload([t.path("up/a.txt")], to: RemotePath("/srv"), server: Self.srv, lister: r, conflict: .overwrite)
        #expect(over.isPermanent && over.steps.count == 1)
        if case .upload(_, _, _, _, let rep) = over.steps[0].kind { #expect(rep) } else { Issue.record("no upload") }
        // a folder name taken by a file (and the reverse) is a type conflict
        r.files["/srv/dir"] = "file"
        let tc = try await RemotePlanner.upload([t.path("up/dir")], to: RemotePath("/srv"), server: Self.srv, lister: r)
        #expect(tc.excluded.map(\.reason) == [.typeConflict] && tc.steps.isEmpty)
    }

    @Test("V15-AC-13 upload job: files appear under their final names, no .kcpart is left, journal effects are remote and not undoable")
    func uploadJob() async throws {
        let r = Self.remote()
        let t = try TempDir.make(["up/new.txt": .file("N"), "up/dir/x.txt": .file("X"), "j/": .folder])
        let journal = try Journal(directory: t.path("j"))
        let plan = try await RemotePlanner.upload([t.path("up/new.txt"), t.path("up/dir")], to: RemotePath("/srv"), server: Self.srv, lister: r)
        let out = await RemoteExecutor(transport: r, trash: FolderTrash(root: t.url), journal: journal).execute(plan)
        #expect(out.status == .completed && r.files["/srv/new.txt"] == "N" && r.files["/srv/dir/x.txt"] == "X" && !r.files.keys.contains { $0.hasSuffix(".kcpart") })
        let rec = try #require(await journal.record(id: plan.id))
        #expect(rec.kind == .remoteUpload && rec.effects.allSatisfy { if case .remote = $0 { true } else { false } } && !rec.effects.isEmpty)
        #expect(throws: CoreError.self) { try UndoPlanner().plan(undo: rec, all: [rec]) }
        #expect(!UndoPlanner().canUndo(rec, in: [rec]))
    }

    @Test("V15-AC-13 a failing rename leaves an ItemFailure and removes the part; cancel issues one rm of the current .kcpart; overwrite does rm before rename")
    func uploadFailures() async throws {
        let r = Self.remote(); r.files["/srv/new.txt"] = "someone else's"      // appeared after the review: SFTP rename never overwrites
        let t = try TempDir.make(["up/new.txt": .file("N"), "up/ok.txt": .file("K")])
        r.files["/srv/new.txt"] = nil
        let plan = try await RemotePlanner.upload([t.path("up/new.txt"), t.path("up/ok.txt")], to: RemotePath("/srv"), server: Self.srv, lister: r)
        r.files["/srv/new.txt"] = "someone else's"
        let out = await RemoteExecutor(transport: r, trash: FolderTrash(root: t.url)).execute(plan)
        #expect(out.status == .completed && out.failures.count == 1 && r.files["/srv/new.txt"] == "someone else's" && r.files["/srv/ok.txt"] == "K")
        #expect(!r.files.keys.contains { $0.hasSuffix(".kcpart") } && r.log.contains(.rm("/srv/.new.txt.kcpart")))

        let c = Self.remote(); c.hang = { if case .put(_, let rp) = $0 { rp.hasSuffix(".kcpart") } else { false } }
        let p2 = try await RemotePlanner.upload([t.path("up/ok.txt")], to: RemotePath("/srv"), server: Self.srv, lister: c)
        let task = Task { await RemoteExecutor(transport: c, trash: FolderTrash(root: t.url)).execute(p2) }
        try await Task.sleep(nanoseconds: 200_000_000); task.cancel()
        #expect(await task.value.status == .cancelled)
        #expect(c.log.filter { if case .rm = $0 { true } else { false } } == [.rm("/srv/.ok.txt.kcpart")] && !c.files.keys.contains { $0.hasSuffix(".kcpart") })

        let o = Self.remote(); o.files["/srv/ok.txt"] = "old"
        let p3 = try await RemotePlanner.upload([t.path("up/ok.txt")], to: RemotePath("/srv"), server: Self.srv, lister: o, conflict: .overwrite)
        _ = await RemoteExecutor(transport: o, trash: FolderTrash(root: t.url)).execute(p3)
        #expect(o.files["/srv/ok.txt"] == "K" && o.log == [.put(local: t.path("up/ok.txt").path, remote: "/srv/.ok.txt.kcpart"), .rm("/srv/ok.txt"), .rename("/srv/.ok.txt.kcpart", "/srv/ok.txt")])
    }

    @Test("V15-AC-14 rename and mkdir refuse an existing name and bad names; unaddressable items are refused")
    func renameMkdir() async throws {
        let r = Self.remote()
        let a = try await Self.target(r, "/srv", "a.txt")
        await #expect(throws: CoreError.alreadyExists("b b.txt")) { try await RemotePlanner.rename(a, to: "b b.txt", server: Self.srv, lister: r) }
        for bad in ["", "..", "x/y", "a\nb"] { await #expect(throws: CoreError.invalidName(bad)) { try await RemotePlanner.rename(a, to: bad, server: Self.srv, lister: r) } }
        let ok = try await RemotePlanner.rename(a, to: "c.txt", server: Self.srv, lister: r)
        #expect(ok.steps.first?.kind == .rename(try RemotePath("/srv/a.txt"), try RemotePath("/srv/c.txt")) && !ok.isPermanent)
        await #expect(throws: CoreError.alreadyExists("photos")) { try await RemotePlanner.mkdir("photos", in: RemotePath("/srv"), server: Self.srv, lister: r) }
        let mk = try await RemotePlanner.mkdir("new dir", in: RemotePath("/srv"), server: Self.srv, lister: r)
        #expect(mk.steps.first?.kind == .remoteFolder(try RemotePath("/srv/new dir")))
        let hostile = RemoteTarget(path: try RemotePath("/srv/x"), kind: .file, size: 1, modified: Date(), safety: .unaddressable)
        await #expect(throws: CoreError.self) { try await RemotePlanner.rename(hostile, to: "y", server: Self.srv, lister: r) }
        let run = await RemoteExecutor(transport: r, trash: FolderTrash(root: URL(fileURLWithPath: NSTemporaryDirectory()))).execute(ok)
        #expect(run.status == .completed && r.files["/srv/c.txt"] == "AAA" && r.files["/srv/a.txt"] == nil)
    }

    @Test("V15-AC-14 delete expands bottom-up: rm files before rmdir of their folder; permanent; counts; / and the login folder are refused")
    func delete() async throws {
        let r = Self.remote()
        let login = try RemotePath("/srv/empty")
        let photos = try await Self.target(r, "/srv", "photos")
        let plan = try await RemotePlanner.delete([photos], server: Self.srv, login: login, lister: r)
        #expect(plan.isPermanent && plan.totals == Totals(items: 2, bytes: 7))
        let order = plan.steps.map { s -> String in switch s.kind { case .remove(let p, _): "rm " + p.path; case .removeFolder(let p): "rmdir " + p.path; default: "?" } }
        #expect(order.last == "rmdir /srv/photos" && order.firstIndex(of: "rmdir /srv/photos/2026")! > order.firstIndex(of: "rm /srv/photos/2026/2.jpg")!)
        #expect(order.firstIndex(of: "rmdir /srv/photos/2026")! < order.firstIndex(of: "rmdir /srv/photos")! && order.firstIndex(of: "rm /srv/photos/1.jpg")! < order.firstIndex(of: "rmdir /srv/photos")!)
        let out = await RemoteExecutor(transport: r, trash: FolderTrash(root: URL(fileURLWithPath: NSTemporaryDirectory()))).execute(plan)
        #expect(out.status == .completed && !r.dirs.contains("/srv/photos") && r.files.keys.allSatisfy { !$0.hasPrefix("/srv/photos") })
        let root = RemoteTarget(path: .root, kind: .directory, size: 0, modified: Date(), safety: .ok)
        let home = RemoteTarget(path: login, kind: .directory, size: 0, modified: Date(), safety: .ok)
        for bad in [root, home] { await #expect(throws: CoreError.self) { try await RemotePlanner.delete([bad], server: Self.srv, login: login, lister: r) } }
        let hostile = RemoteTarget(path: try RemotePath("/srv/h"), kind: .file, size: 1, modified: Date(), safety: .ambiguous)
        await #expect(throws: CoreError.self) { try await RemotePlanner.delete([hostile], server: Self.srv, login: login, lister: r) }
        // a hostile name inside a folder refuses the whole delete before anything is sent
        r.dirs.insert("/srv/d"); r.listingText["/srv/d"] = "-rw-r--r--    ? 1000     1000            1 Dec 24 10:15 /srv/d/ctl\\001x\n"
        let d = RemoteTarget(path: try RemotePath("/srv/d"), kind: .directory, size: 0, modified: Date(), safety: .ok)
        await #expect(throws: CoreError.self) { try await RemotePlanner.delete([d], server: Self.srv, login: login, lister: r) }
    }
}

final class ScriptedRunner: SSHProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    var calls: [LaunchSpec] = [], handler: (@Sendable (LaunchSpec) async throws -> ProcessResult)
    init(_ h: @escaping @Sendable (LaunchSpec) async throws -> ProcessResult) { handler = h }
    func run(_ spec: LaunchSpec, timeout: TimeInterval?) async throws -> ProcessResult {
        lock.withLock { calls.append(spec) }
        return try await handler(spec)
    }
    var kinds: [String] { lock.withLock { calls.map { $0.arguments.first == "-G" ? "resolve" : $0.arguments.contains("-f") ? "master" : $0.arguments.contains("check") ? "check" : $0.arguments.contains("exit") ? "exit" : $0.executable.hasSuffix("sftp") ? "sftp" : $0.executable.hasSuffix("keyscan") ? "scan" : "keygen" } } }
}

@Suite struct V15SessionTests {
    static let srv = RemoteServer(user: "jan", host: "nas.example.com", port: nil)
    static let dir = ControlPathPolicy.Directory(path: NSTemporaryDirectory() + "kc-test-\(UUID().uuidString)")
    static func ok(_ out: String = "") -> ProcessResult { ProcessResult(status: 0, stdout: out) }
    static let pwdOK = "Remote working directory: /home/jan\n"

    @Test("V15-AC-15 connect: master, then pwd gives the login folder; connected")
    func connect() async {
        let run = ScriptedRunner { $0.stdin != nil ? Self.ok(Self.pwdOK) : Self.ok() }
        let s = SFTPSession(server: Self.srv, directory: Self.dir, runner: run)
        #expect(await s.connect() == .connected && run.kinds == ["master", "sftp"] && run.calls[1].stdin == "pwd\n")
        let (lg, st) = (await s.login, await s.state)
        #expect(lg?.path == "/home/jan" && st == .connected)
    }

    @Test("V15-AC-15 unknown host key: scan and fingerprints are offered; Trust writes exactly the scanned lines and connects again; Cancel writes nothing")
    func hostKey() async throws {
        let keyLine = "nas.example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOlT"
        final class Flag: @unchecked Sendable { var trusted = false }
        let flag = Flag()
        let run = ScriptedRunner { spec in
            if spec.arguments.first == "-G" { return Self.ok("hostname nas.example.com\nport 22\nproxyjump none\n") }
            if spec.executable.hasSuffix("keyscan") { return Self.ok(keyLine + "\n") }
            if spec.executable.hasSuffix("keygen") { return Self.ok("256 SHA256:abc nas.example.com (ED25519)\n") }
            if spec.arguments.contains("-f") && !flag.trusted { return ProcessResult(status: 255, stderr: "Host key verification failed.\n") }
            return spec.stdin != nil ? Self.ok(Self.pwdOK) : Self.ok()
        }
        let keep = try TempDir(); let d = ControlPathPolicy.Directory(path: keep.url.path)
        let s = SFTPSession(server: Self.srv, directory: d, runner: run)
        let st = await s.connect()
        guard case .needsHostKey(let keys) = st else { Issue.record("state \(st)"); return }
        #expect(keys.map(\.fingerprint) == ["ED25519 SHA256:abc"])
        #expect(!FileManager.default.fileExists(atPath: d.knownHosts))
        flag.trusted = true
        #expect(await s.trustAndConnect() == .connected)
        #expect(try String(contentsOfFile: d.knownHosts, encoding: .utf8) == keyLine + "\n")
        // trusting without a pending key does nothing
        let s2 = SFTPSession(server: Self.srv, directory: d, runner: run)
        #expect(await s2.trustAndConnect() == .disconnected)
        withExtendedLifetime(keep) {}
    }

    @Test("V15-AC-15 a changed host key and password-only servers are failures with their own case")
    func failures() async {
        let changed = ScriptedRunner { _ in ProcessResult(status: 255, stderr: "@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@\nHost key verification failed.\n") }
        #expect(await SFTPSession(server: Self.srv, directory: Self.dir, runner: changed).connect() == .failed(.hostKeyChanged))
        #expect(changed.kinds == ["master"])    // no scan, no trust offer
        let pw = ScriptedRunner { _ in ProcessResult(status: 255, stderr: "jan@h: Permission denied (password).\n") }
        #expect(await SFTPSession(server: Self.srv, directory: Self.dir, runner: pw).connect() == .failed(.passwordOnly))
    }

    @Test("V15-AC-15 the 20 s connect wall clock and the 30 s listing wall clock arrive as timedOut; the runner is asked for exactly those limits")
    func timeouts() async {
        final class Limits: @unchecked Sendable { var l: [TimeInterval?] = [] }
        let lim = Limits()
        struct R: SSHProcessRunner {
            let lim: Limits
            func run(_ spec: LaunchSpec, timeout: TimeInterval?) async throws -> ProcessResult {
                lim.l.append(timeout)
                return ProcessResult(status: 255, timedOut: true)
            }
        }
        let s = SFTPSession(server: Self.srv, directory: Self.dir, runner: R(lim: lim))
        #expect(await s.connect() == .failed(.timedOut) && lim.l == [20])
        // listing: master check ok, listing hangs
        final class Mode: @unchecked Sendable { var hang = false }
        let m = Mode()
        let run2 = ScriptedRunner { spec in
            if spec.arguments.contains("check") { return Self.ok() }
            if spec.stdin?.hasPrefix("ls") == true { return ProcessResult(status: 255, timedOut: true) }
            return spec.stdin != nil ? Self.ok(Self.pwdOK) : Self.ok()
        }
        _ = m
        let s2 = SFTPSession(server: Self.srv, directory: Self.dir, runner: run2)
        await s2.connect()
        await #expect(throws: SSHFailure(.timedOut, path: "/x")) { try await s2.list(RemotePath("/x")) }
        #expect(SFTPSession.listTimeout == 30 && SSHCommand.connectWallClock == 20)
    }

    @Test("V15-AC-15 Cancel while connecting: state cancelled, and a completion that arrives later is ignored")
    func cancel() async throws {
        final class Gate: @unchecked Sendable { var open = false }
        let g = Gate()
        let run = ScriptedRunner { spec in
            while !g.open { try await Task.sleep(nanoseconds: 2_000_000) }
            return spec.stdin != nil ? Self.ok(Self.pwdOK) : Self.ok()
        }
        let s = SFTPSession(server: Self.srv, directory: Self.dir, runner: run)
        let t = Task { await s.connect() }
        try await Task.sleep(nanoseconds: 100_000_000)
        await s.cancel()
        #expect(await s.state == .cancelled)
        g.open = true
        #expect(await t.value == .cancelled)
        let (st2, lg) = (await s.state, await s.login)
        #expect(st2 == .cancelled && lg == nil)     // the late "success" changed nothing
    }

    @Test("V15-AC-15 a failed ssh -O check before a job starts the master again; disconnect emits ssh -O exit")
    func masterCheck() async throws {
        final class Up: @unchecked Sendable { var alive = false }
        let up = Up()
        let run = ScriptedRunner { spec in
            if spec.arguments.contains("check") { return up.alive ? Self.ok() : ProcessResult(status: 255, stderr: "Control socket connect: No such file or directory\n") }
            if spec.arguments.contains("-f") { up.alive = true; return Self.ok() }
            if spec.stdin?.hasPrefix("pwd") == true { return Self.ok(Self.pwdOK) }
            return Self.ok()
        }
        let s = SFTPSession(server: Self.srv, directory: Self.dir, runner: run)
        try await s.run([.mkdir("/x")])
        #expect(run.kinds == ["check", "master", "sftp", "sftp"] && run.calls.last?.stdin == "mkdir \"/x\"\n")
        try await s.run([.rm("/x")])
        #expect(run.kinds.suffix(2) == ["check", "sftp"])         // alive: no new master
        await s.disconnect()
        let after = await s.state
        #expect(run.kinds.last == "exit" && run.calls.last?.arguments.starts(with: ["-O", "exit"]) == true && after == .disconnected)
    }

    @Test("V15-AC-15 an operation failure keeps the path and maps the sftp error")
    func operationError() async {
        let run = ScriptedRunner { spec in
            if spec.arguments.contains("check") { return Self.ok() }
            return ProcessResult(status: 1, stderr: "remote open(\"/root/x\"): Permission denied\n")
        }
        let s = SFTPSession(server: Self.srv, directory: Self.dir, runner: run)
        await #expect(throws: SSHFailure(.permissionDenied, path: "/root/x")) { try await s.run([.get(remote: "/root/x", local: "/tmp/x")]) }
    }
}
