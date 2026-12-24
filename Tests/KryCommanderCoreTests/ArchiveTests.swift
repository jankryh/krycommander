import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct ArchiveTests {
    static var dir: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/tar") }
    static func text(_ n: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }
    static func parse(_ n: String, year: Int = 2026) throws -> [ZipEntry] { try TarListing.parse(try text(n), referenceYear: year) }
    static func ymd(_ d: Date?) -> String {
        guard let d else { return "nil" }
        var c = Calendar(identifier: .gregorian); c.timeZone = .current
        let x = c.dateComponents([.year, .month, .day], from: d); return "\(x.year!)-\(x.month!)-\(x.day!)"
    }

    @Test("V13-AC-17 detect: every extension, case-insensitive, .tar.gz vs .tgz, plain .gz is nil; canCreate and isReadOnly")
    func detect() {
        let cases: [(String, ArchiveFormat)] = [
            ("a.zip", .zip), ("a.tar", .tar), ("a.tar.gz", .tarGz), ("a.tgz", .tarGz), ("a.tar.bz2", .tarBz2), ("a.tbz", .tarBz2),
            ("a.tbz2", .tarBz2), ("a.tar.xz", .tarXz), ("a.txz", .tarXz), ("a.7z", .sevenZip), ("a.rar", .rar), ("a.iso", .iso),
            ("a.cpio", .cpio), ("a.xar", .xar), ("A.TAR.GZ", .tarGz), ("B.TGZ", .tarGz), ("x.Tar.Xz", .tarXz), ("a.b.7Z", .sevenZip),
        ]
        for (n, f) in cases { #expect(ArchiveFormat.detect(n) == f, "\(n)") }
        for n in ["a.gz", "a.bz2", "a.xz", "a.txt", "tgz", ".tar.gz", "zip", "a.tar.gz.bak"] { #expect(ArchiveFormat.detect(n) == nil, "\(n)") }
        #expect(Set(ArchiveFormat.allCases.filter(\.canCreate)) == [.zip, .tarGz, .tarXz, .sevenZip])
        #expect(ArchiveFormat.allCases.filter { !$0.isReadOnly } == [.zip])
        #expect(ArchiveFormat.tarGz.fileExtension == "tar.gz" && ArchiveFormat.sevenZip.fileExtension == "7z")
    }

    @Test("V13-AC-18 listings of 7z, iso, tar.xz, tar.gz, cpio, xar, rar: names, sizes, folder flags, dates, Czech names, links")
    func parseFixtures() throws {
        for f in ["list-7z", "list-cpio", "list-iso", "list-tar.gz", "list-tar.xz", "list-xar"] {
            let e = try Self.parse(f + ".txt")
            let byName = Dictionary(uniqueKeysWithValues: e.map { ($0.name, $0) })
            #expect(Set(byName.keys) == ["dir/", "sub/", "dir/hello.txt", "příloha.txt", "with space.txt", "link", "sub/-dash.txt"], "\(f): \(byName.keys.sorted())")
            #expect(byName["dir/"]?.isDirectory == true && byName["dir/hello.txt"]?.size == 6 && byName["sub/-dash.txt"]?.size == 1, "\(f)")
            #expect(byName["link"]?.isLink == true && byName["link"]?.isUnsafe == true, "\(f)")
            #expect(byName["sub/-dash.txt"]?.isUnsafe == false, "\(f): a dash inside a path is safe, only a leading one is not")
            #expect(Self.ymd(byName["dir/hello.txt"]?.modified) == "2020-1-2" && Self.ymd(byName["with space.txt"]?.modified) == "2026-12-20", "\(f)")
        }
        // a name with spaces survives; so do the escapes (\305\231 = ř) in cpio / iso where owner and group are numeric
        let cpio = try Self.parse("list-cpio.txt")
        #expect(cpio.contains { $0.name == "příloha.txt" && $0.archiveName == "./příloha.txt" })
        let rar = try Self.parse("synthetic-rar.txt")
        #expect(rar.map(\.name) == ["Docs/report.pdf", "Docs/", "Docs/notes with spaces.txt"] && rar[1].isDirectory && rar[0].size == 1024)
        // owner = "Domain Users" (space) parses; hard link ("link to") is cut off and flagged; FIFO is unsafe
        let x = Dictionary(uniqueKeysWithValues: try Self.parse("extras.tar.txt").map { ($0.name, $0) })
        #expect(x["příloha.txt"]?.size == 6 && x["with space.txt"]?.name == "with space.txt")
        #expect(x["dir/hello.txt"]?.isLink == true && x["dir/hello.txt"]?.isUnsafe == true && x["hard"]?.isLink == false)
        #expect(x["fifo"]?.isUnsafe == true && x["hard"]?.isUnsafe == false)
        // both date styles; a time without year in the future of `today` belongs to the previous year
        let y = try Self.parse("synthetic-year.txt")
        #expect(Self.ymd(y[1].modified) == "2026-12-20" && Self.ymd(y[3].modified) == "2024-2-29")
        let now = Date(timeIntervalSince1970: 1_780_272_000)      // 2026-06-01
        let z = try TarListing.parse(try Self.text("synthetic-year.txt"), referenceYear: 2026, today: now)
        #expect(Self.ymd(z[2].modified) == "2025-6-15" && Self.ymd(z[1].modified) == "2025-12-20" && Self.ymd(z[3].modified) == "2024-2-29")
    }

    @Test("V13-AC-19 a line that does not parse fails the whole listing as corruptArchive; an empty listing has no entries")
    func parseFailsClosed() throws {
        #expect(try TarListing.parse("", referenceYear: 2026).isEmpty && (try TarListing.parse("\n\n", referenceYear: 2026)).isEmpty)
        for bad in ["garbage", "-rw-r--r-- 0 a b 1 Foo  1 2020 x", "-rw-r--r--  0 u g notasize Jan  1  2020 x", "-rw-r--r--  0 u g 1 Jan  1  2020 bad\\9zz"] {
            #expect(throws: CoreError.self) { try TarListing.parse(bad, referenceYear: 2026) }
        }
        let good = "-rw-r--r--  0 u g 1 Jan  1  2020 a\n"
        #expect(throws: CoreError.corruptArchive("nope")) { try TarListing.parse(good + "nope\n", referenceYear: 2026) }
        #expect(try TarListing.parse(good, referenceYear: 2026).count == 1)
    }

    @Test("V13-AC-20 absolute, .., leading -, NUL, empty, symlink, hard link, device and FIFO members are unsafe: hidden, excluded with reason")
    func unsafeMembers() throws {
        let e = try Self.parse("synthetic-evil.txt")
        let unsafe = Dictionary(uniqueKeysWithValues: e.map { ($0.archiveName, $0.isUnsafe) })
        #expect(unsafe["ok.txt"] == false)
        for n in ["../escape.txt", "dir/../../escape2.txt", "/tmp/abs.txt", "./-rf", "link", "hard", "dev/null", "fifo"] { #expect(unsafe[n] == true, "\(n)") }
        #expect(e.contains { $0.archiveName.contains("\0") && $0.isUnsafe })
        // browsing hides them
        let archive = URL(fileURLWithPath: "/tmp/x.7z")
        let names = ZipBrowser.entries(e, in: "", archive: archive, modified: tOld).map(\.name)
        #expect(names == ["ok.txt", "back\\slash.txt"] || names == ["ok.txt"], "\(names)")
        // the extract plan lists them as excluded with the reason and never passes them to tar
        let t = try TempDir.make(["out/": .folder, "x.7z": .file("x")])
        let plan = try ZipPlanner().extract(entries: e, format: .sevenZip, archive: t.path("x.7z"), into: t.path("out"))
        #expect(plan.members.contains("ok.txt") && !plan.members.contains("../escape.txt") && !plan.members.contains("link"))
        #expect(plan.skipped.contains(ZipSkipped(name: "../escape.txt", reason: .unsafe)) && plan.skipped.contains(ZipSkipped(name: "link", reason: .unsafe)))
        #expect(plan.skipped.allSatisfy { $0.reason == .unsafe } && plan.format == .sevenZip)
        // only unsafe members selected -> nothing to do
        #expect(throws: CoreError.noOp) {
            try ZipPlanner().extract(entries: e, format: .sevenZip, archive: t.path("x.7z"), members: ["../escape.txt", "link"], into: t.path("out"))
        }
    }

    @Test("V13-AC-21 exact argv and environment per format")
    func argv() {
        let a = URL(fileURLWithPath: "/data/a.tar.xz"), s = URL(fileURLWithPath: "/tmp/stg")
        let l = ArchiveCommand.list(a)
        #expect(l.argv == ["/usr/bin/tar", "-t", "-v", "-f", "/data/a.tar.xz"] && l.environment == ["LC_ALL": "C"])
        let x = ArchiveCommand.extract(archive: a, members: ["dir/a[1].txt", "b*", "-weird"], into: s)
        #expect(x.argv == ["/usr/bin/tar", "-x", "-f", "/data/a.tar.xz", "-C", "/tmp/stg", "--no-same-owner", "--no-same-permissions", "--no-recursion", "--",
                           "dir/a\\[1\\].txt", "b\\*", "-weird"] && x.environment == ["LC_ALL": "C"])
        let out = URL(fileURLWithPath: "/tmp/out.x"), p = URL(fileURLWithPath: "/src")
        let want: [(ArchiveFormat, [String])] = [(.tarGz, ["-z"]), (.tarXz, ["-J"]), (.sevenZip, ["--format", "7zip"])]
        for (f, mode) in want {
            let c = ArchiveCommand.create(format: f, parent: p, names: ["-n", "@x", "a b"], archive: out)
            #expect(c.argv == ["/usr/bin/tar", "-c"] + mode + ["-f", "/tmp/out.x", "-C", "/src", "--", "./-n", "./@x", "./a b"], "\(f)")
            #expect(c.environment == ["LC_ALL": "C", "COPYFILE_DISABLE": "1"])
        }
        #expect(ArchiveCommand.listTimeout == 60)
    }

    @Test("V13-AC-22 SafeExtract refuses symlinks, hard links, FIFOs and missing outputs; clean staging is published without overwrite and undone")
    func safeExtract() async throws {
        let ok = try TempDir.make(["s/dir/a.txt": .file("A"), "s/b.txt": .file("B")])
        #expect(throws: Never.self) { try SafeExtract.validate(staging: ok.path("s"), outputs: ["dir", "b.txt"]) }
        #expect(throws: CoreError.unsafeArchive(ok.path("s/nope").path)) { try SafeExtract.validate(staging: ok.path("s"), outputs: ["nope"]) }

        let inside = try TempDir.make(["s/a.txt": .file("A"), "s/l": .symlink("a.txt")])               // link inside staging
        #expect(throws: CoreError.unsafeArchive(inside.path("s/l").path)) { try SafeExtract.validate(staging: inside.path("s"), outputs: []) }
        let out = try TempDir.make(["s/d/": .folder, "s/d/l": .symlink("/etc")])                        // pointing outside
        #expect(throws: CoreError.unsafeArchive(out.path("s/d/l").path)) { try SafeExtract.validate(staging: out.path("s"), outputs: []) }
        let hard = try TempDir.make(["s/a.txt": .file("A")])
        try FileManager.default.linkItem(at: hard.path("s/a.txt"), to: hard.path("s/b.txt"))
        #expect(throws: CoreError.self) { try SafeExtract.validate(staging: hard.path("s"), outputs: []) }
        let fifo = try TempDir.make(["s/": .folder])
        #expect(mkfifo(fifo.path("s/p").path, 0o644) == 0)
        #expect(throws: CoreError.unsafeArchive(fifo.path("s/p").path)) { try SafeExtract.validate(staging: fifo.path("s"), outputs: []) }
        #expect(throws: CoreError.self) { try SafeExtract.validate(staging: fifo.path("missing"), outputs: []) }

        // executor: a staging that was poisoned by the fake runner publishes nothing and journals nothing
        let t = try TempDir.make(["x.7z": .file("x"), "out/": .folder])
        let entries = try Self.parse("list-7z.txt")
        let plan = try ZipPlanner().extract(entries: entries, format: .sevenZip, archive: t.path("x.7z"), members: ["dir/"], into: t.path("out"))
        let journal = try Journal(directory: t.path("j"))
        let poisoned = ZipExecutor(run: { c in
            let stg = URL(fileURLWithPath: c.arguments[c.arguments.firstIndex(of: "-C")! + 1])
            try FileManager.default.createDirectory(at: stg.appendingPathComponent("dir"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: stg.appendingPathComponent("dir/evil").path, withDestinationPath: "/etc")
        }, trash: FolderTrash(root: t.url), journal: journal)
        let bad = await poisoned.execute(plan)
        #expect(bad.status == .failed && bad.created.isEmpty && !t.exists("out/dir"))
        #expect(await journal.record(id: plan.operation.id)?.effects.isEmpty == true)

        // clean run: published, journaled, undo trashes
        let t2 = try TempDir.make(["x.7z": .file("x"), "out/": .folder])
        let plan2 = try ZipPlanner().extract(entries: entries, format: .sevenZip, archive: t2.path("x.7z"), members: ["dir/"], into: t2.path("out"))
        let j2 = try Journal(directory: t2.path("j"))
        let clean = ZipExecutor(run: { c in
            let stg = URL(fileURLWithPath: c.arguments[c.arguments.firstIndex(of: "-C")! + 1])
            try FileManager.default.createDirectory(at: stg.appendingPathComponent("dir"), withIntermediateDirectories: true)
            try "hello\n".write(to: stg.appendingPathComponent("dir/hello.txt"), atomically: true, encoding: .utf8)
        }, trash: FolderTrash(root: t2.url), journal: j2)
        let good = await clean.execute(plan2)
        #expect(good.status == .completed && t2.read("out/dir/hello.txt") == "hello\n")
        let rec = try #require(await j2.record(id: plan2.operation.id))
        #expect(rec.effects.count == 1)
        let undo = try UndoPlanner().plan(undo: rec, all: await j2.records())
        let rep = await UndoExecutor(trash: FolderTrash(root: t2.url), journal: j2).run(undo)
        #expect(rep.completed && !t2.exists("out/dir"))
        // no overwrite: the output name appeared meanwhile -> refused
        try FileManager.default.createDirectory(at: t2.path("out/dir"), withIntermediateDirectories: true)
        #expect(throws: CoreError.alreadyExists(t2.path("out/dir").path)) {
            try ZipPlanner().extract(entries: entries, format: .sevenZip, archive: t2.path("x.7z"), members: ["dir/"], into: t2.path("out"))
        }
    }

    @Test("V13-AC-22 ZIP extraction runs the same validation")
    func zipValidated() async throws {
        let t = try TempDir.make(["out/": .folder])
        let zip = ZipTests.fixtures.appendingPathComponent("deflate.zip")
        let plan = try ZipPlanner().extract(zip, into: t.path("out"))
        let poisoned = ZipExecutor(run: { c in
            let stg = URL(fileURLWithPath: c.arguments.last!)
            try FileManager.default.createDirectory(at: stg.appendingPathComponent("docs"), withIntermediateDirectories: true)
            try "x".write(to: stg.appendingPathComponent("příloha.txt"), atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(atPath: stg.appendingPathComponent("docs/l").path, withDestinationPath: "/etc")
        }, trash: FolderTrash(root: t.url))
        let out = await poisoned.execute(plan)
        #expect(out.status == .failed && t.names("out").isEmpty)
    }

    @Test("V13-AC-23 classify: 0 = success; ncrypt / assphrase = encryptedArchive; anything else corruptArchive (first 500 chars)")
    func classify() {
        #expect(ArchiveCommand.classify(status: 0, stderr: "warning: whatever") == nil)
        #expect(ArchiveCommand.classify(status: 1, stderr: "bsdtar: Encrypted entry", archive: "a.7z") == .encryptedArchive("a.7z"))
        #expect(ArchiveCommand.classify(status: 1, stderr: "Passphrase required for this entry", archive: "a.7z") == .encryptedArchive("a.7z"))
        #expect(ArchiveCommand.classify(status: 1, stderr: "bsdtar: Incorrect passphrase", archive: "a.rar") == .encryptedArchive("a.rar"))
        #expect(ArchiveCommand.classify(status: 1, stderr: "bsdtar: Archive is encrypted (ncrypted)", archive: "a.7z") == .encryptedArchive("a.7z"))
        #expect(ArchiveCommand.classify(status: 2, stderr: "bsdtar: Truncated 7-Zip file body") == .corruptArchive("bsdtar: Truncated 7-Zip file body"))
        if case .corruptArchive(let s)? = ArchiveCommand.classify(status: 1, stderr: String(repeating: "x", count: 900)) { #expect(s.count == 500) } else { Issue.record("not corrupt") }
        #expect(CoreError.encryptedArchive("a").localizationKey == "error.encryptedArchive")
    }

    @Test("V13-AC-24 create plan: unique names, staging then no-overwrite publish, undo trashes the archive")
    func createPlan() async throws {
        let t = try TempDir.make(["Photos/a.jpg": .file("J"), "x.txt": .file("X"), "y.txt": .file("Y"), "Archive.7z": .file("old"),
                                  "Photos.tar.gz": .file("old"), "out/": .folder, "Archive.tar.xz": .file("old")])
        let planner = ZipPlanner()
        #expect(try planner.create([t.path("Photos")], in: t.url, format: .tarGz).archive.lastPathComponent == "Photos 2.tar.gz")
        #expect(try planner.create([t.path("Photos")], in: t.path("out"), format: .tarGz).archive.lastPathComponent == "Photos.tar.gz")
        #expect(try planner.create([t.path("x.txt"), t.path("y.txt")], in: t.url, format: .sevenZip).archive.lastPathComponent == "Archive 2.7z")
        #expect(try planner.create([t.path("x.txt"), t.path("y.txt")], in: t.url, format: .tarXz).archive.lastPathComponent == "Archive 2.tar.xz")
        #expect(try planner.create([t.path("x.txt")], in: t.url, format: .zip).archive.lastPathComponent == "x.txt.zip")
        #expect(throws: CoreError.unsupportedArchive("rar")) { try planner.create([t.path("x.txt")], in: t.url, format: .rar) }
        #expect(throws: CoreError.self) { try planner.create([t.path("x.txt"), t.path("Photos/a.jpg")], in: t.url, format: .sevenZip) }

        let plan = try planner.create([t.path("Photos")], in: t.path("out"), format: .tarGz)
        let journal = try Journal(directory: t.path("j"))
        let seen = Seen()
        let ex = ZipExecutor(run: { c in
            seen.set(c.argv, c.environment)
            try "tgz".write(to: URL(fileURLWithPath: c.arguments[c.arguments.firstIndex(of: "-f")! + 1]), atomically: true, encoding: .utf8)
        }, trash: FolderTrash(root: t.url), journal: journal)
        let out = await ex.execute(plan)
        #expect(out.status == .completed && t.read("out/Photos.tar.gz") == "tgz")
        #expect(seen.argv.contains("-z") && seen.argv.contains("./Photos") && seen.argv.contains(t.url.path) && seen.env["COPYFILE_DISABLE"] == "1")
        #expect(!t.names().contains { $0.hasPrefix("krycommander-") })
        let rec = try #require(await journal.record(id: plan.operation.id))
        let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
        #expect(await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(undo).completed && !t.exists("out/Photos.tar.gz"))
        // the name appeared between review and run: refused, nothing overwritten
        try "mine".write(to: t.path("out/Photos.tar.gz"), atomically: true, encoding: .utf8)
        let again = await ex.execute(plan)
        #expect(again.status == .failed && t.read("out/Photos.tar.gz") == "mine")
    }

    @Test("V13-AC-25 insert and drop onto a non-ZIP archive are refused")
    func readOnly() throws {
        let t = try TempDir.make(["new.txt": .file("N"), "a.7z": .file("x"), "a.tar.gz": .file("x")])
        for n in ["a.7z", "a.tar.gz"] {
            #expect(throws: CoreError.unsupportedArchive(t.path(n).path)) { try ZipPlanner().insert([t.path("new.txt")], into: t.path(n), policy: .skip) }
            #expect(DropRules.acceptsDrop(ontoArchive: t.path(n)) == false)
        }
        #expect(DropRules.acceptsDrop(ontoArchive: URL(fileURLWithPath: "/x/a.zip")) && DropRules.acceptsDrop(ontoArchive: URL(fileURLWithPath: "/x/a.ZIP")))
    }

    @Test("V13-AC-20 browsing a tar listing: one level, folders inferred from member paths, `./` and the root entry removed")
    func browseTar() throws {
        let e = try Self.parse("list-tar.xz.txt")
        let a = URL(fileURLWithPath: "/x/a.tar.xz")
        let root = ZipBrowser.entries(e, in: "", archive: a, modified: tOld)
        #expect(root.map(\.name) == ["dir", "sub", "příloha.txt", "with space.txt"])         // `link` (symlink) is hidden
        let sub = ZipBrowser.entries(e, in: "sub/", archive: a, modified: tOld)
        #expect(sub.map(\.name) == ["-dash.txt"] && ZipBrowser.member(of: sub[0], archive: a) == "sub/-dash.txt")
    }

    @Test("V13-AC-21 a real tar run on this host: the built create argv works with a leading-dash name and extract needs `--`-safe members")
    func realTarRoundTrip() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/tar") else { return }
        // Only portable parts: GNU tar (Linux CI) prints another `-tv` format and has no `--format 7zip`.
        let t = try TempDir.make(["src/-odd name.txt": .file("hi"), "src/sub/b.txt": .file("B"), "out/": .folder])
        let archive = t.path("out/a.tar.gz")
        func run(_ c: ZipCommand) throws -> (Int32, String) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: c.executable); p.arguments = c.arguments
            var env = ProcessInfo.processInfo.environment; env.merge(c.environment) { $1 }; p.environment = env
            let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
            try p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return (p.terminationStatus, String(decoding: d, as: UTF8.self))
        }
        #expect(try run(ArchiveCommand.create(format: .tarGz, parent: t.path("src"), names: ["-odd name.txt", "sub"], archive: archive)).0 == 0)
        let plain = ZipCommand(executable: "/usr/bin/tar", arguments: ["-t", "-f", archive.path], cwd: nil)
        let names = try run(plain).1.split(separator: "\n").map(String.init)
        #expect(Set(names) == ["./-odd name.txt", "./sub/", "./sub/b.txt"])
        let stg = t.path("stg"); try FileManager.default.createDirectory(at: stg, withIntermediateDirectories: true)
        #expect(try run(ArchiveCommand.extract(archive: archive, members: ["./sub/", "./sub/b.txt"], into: stg)).0 == 0)
        #expect(t.read("stg/sub/b.txt") == "B" && !t.exists("stg/-odd name.txt"))
        try SafeExtract.validate(staging: stg, outputs: ["sub"])
    }
}

final class Seen: @unchecked Sendable {   // lock-guarded capture of what the fake runner was asked to run
    private let lock = NSLock()
    private var a: [String] = [], e: [String: String] = [:]
    var argv: [String] { lock.withLock { a } }
    var env: [String: String] { lock.withLock { e } }
    func set(_ a: [String], _ e: [String: String]) { lock.withLock { self.a = a; self.e = e } }
}

@Suite struct TarExtractRealTests {
    @Test("V13-AC-21 extracting a folder whose unsafe members were skipped: only the safe members land, the job completes")
    func directoryMemberDoesNotRecurse() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/tar") else { return }
        let t = try TempDir.make(["src/dir/ok.txt": .file("OK"), "out/": .folder])
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: t.path("src/dir/evil").path, withDestinationPath: "/etc")
        try fm.linkItem(at: t.path("src/dir/ok.txt"), to: t.path("src/dir/hard"))
        @Sendable func run(_ c: ZipCommand) throws {
            let p = Process(); p.executableURL = URL(fileURLWithPath: c.executable); p.arguments = c.arguments
            var env = ProcessInfo.processInfo.environment; env.merge(c.environment) { $1 }; p.environment = env
            let e = Pipe(); p.standardError = e; p.standardOutput = Pipe()
            try p.run(); let err = e.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            if p.terminationStatus != 0 { throw CoreError.corruptArchive(String(decoding: err, as: UTF8.self)) }
        }
        let archive = t.path("a.tar")
        try run(ZipCommand(executable: "/usr/bin/tar", arguments: ["-c", "-f", archive.path, "-C", t.path("src").path, "./dir"], cwd: nil))
        // Listing as bsdtar prints it (the host may have GNU tar, whose format differs).
        let listing = """
        drwxr-xr-x  0 u g 0 Jan  2  2020 ./dir/
        -rw-r--r--  0 u g 2 Jan  2  2020 ./dir/ok.txt
        lrwxrwxrwx  0 u g 0 Jan  2  2020 ./dir/evil -> /etc
        hrw-r--r--  0 u g 0 Jan  2  2020 ./dir/hard link to ./dir/ok.txt
        """
        let entries = try TarListing.parse(listing, referenceYear: 2026)
        let plan = try ZipPlanner().extract(entries: entries, format: .tar, archive: archive, members: nil, into: t.path("out"))
        #expect(plan.skipped.count == 2 && plan.members == ["./dir/", "./dir/ok.txt"])
        let out = await ZipExecutor(run: { try run($0) }, trash: FolderTrash(root: t.url)).execute(plan)
        #expect(out.status == .completed)
        #expect(t.read("out/dir/ok.txt") == "OK" && !t.exists("out/dir/evil") && !t.exists("out/dir/hard"))
    }

    @Test("V13-AC-18 bsdtar's C escapes for control characters decode and mark the entry unsafe instead of failing the listing")
    func controlEscapes() throws {
        let e = try TarListing.parse("-rw-r--r--  0 u g 1 Jan  2  2020 ./new\\nline.txt\n-rw-r--r--  0 u g 1 Jan  2  2020 ./ok.txt\n", referenceYear: 2026)
        #expect(e.count == 2 && e[0].isUnsafe && !e[1].isUnsafe)
    }
}
