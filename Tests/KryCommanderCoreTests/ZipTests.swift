import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct ZipTests {
    static var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    }
    func fx(_ n: String) -> URL { Self.fixtures.appendingPathComponent(n) }

    @Test("M2-AC-16 reader lists Store, Deflate, UTF-8 names, directories")
    func listing() throws {
        let d = try ZipReader.entries(of: fx("deflate.zip"))
        #expect(d.map(\.name) == ["docs/", "docs/readme.txt", "příloha.txt"])
        #expect(d[0].isDirectory && !d[1].isDirectory && d[1].size == 480 && d[1].method == 8 && !d[1].isEncrypted)
        let s = try ZipReader.entries(of: fx("store.zip"))
        #expect(s[0].name == "a.txt" && s[0].size == 6 && s[0].method == 0 && !s[0].isUnsafe)
    }

    @Test("M2-AC-16 CP437 names, encrypted flag, unsafe members")
    func flags() throws {
        #expect(try ZipReader.entries(of: fx("cp437.zip")).map(\.name) == ["café.txt"])
        #expect(try ZipReader.entries(of: fx("encrypted.zip"))[0].isEncrypted)
        let s = try ZipReader.entries(of: fx("store.zip"))
        #expect(s.map(\.isUnsafe) == [false, true, true])           // "../evil.txt", "/abs.txt"
    }

    @Test("M2-AC-16 ZIP64 and corrupt directory throw typed errors")
    func errors() {
        #expect(throws: CoreError.unsupportedArchive(fx("zip64.zip").path)) { try ZipReader.entries(of: fx("zip64.zip")) }
        #expect(throws: CoreError.corruptArchive(fx("corrupt.zip").path)) { try ZipReader.entries(of: fx("corrupt.zip")) }
        #expect(throws: CoreError.corruptArchive("x")) { try ZipReader.entries(in: Data([1, 2, 3]), path: "x") }
    }

    @Test("M2-AC-17 create plan picks a unique archive name and lists sources; exact argv")
    func create() throws {
        let t = try TempDir.make(["docs/a.txt": .file("A"), "docs.zip": .file("old"), "b.txt": .file("B")])
        let p = try ZipPlanner().create([t.path("docs"), t.path("b.txt")], in: t.url, name: "docs")
        #expect(p.archive.lastPathComponent == "docs 2.zip" && p.operation.kind == .zipCreate && p.operation.topLevel.count == 2)
        #expect(p.command?.argv == ["/usr/bin/ditto", "-c", "-k", "--keepParent", t.path("docs").path, t.path("b.txt").path, p.archive.path])
        let single = try ZipPlanner().create([t.path("b.txt")], in: t.url)
        #expect(single.archive.lastPathComponent == "b.txt.zip")
    }

    @Test("M2-AC-17 extract plan refuses existing outputs, excludes unsafe/encrypted with reasons; argv")
    func extract() throws {
        let t = try TempDir.make(["out/a.txt": .file("exists"), "free": .folder])
        #expect(throws: CoreError.alreadyExists(t.path("out/a.txt").path)) { try ZipPlanner().extract(fx("store.zip"), into: t.path("out")) }
        let p = try ZipPlanner().extract(fx("store.zip"), into: t.path("free"))
        #expect(p.members == ["a.txt"] && p.outputs == ["a.txt"] && p.operation.kind == .zipExtract)
        #expect(p.skipped == [ZipSkipped(name: "../evil.txt", reason: .unsafe), ZipSkipped(name: "/abs.txt", reason: .unsafe)])
        let partial = try ZipPlanner().extract(fx("deflate.zip"), members: ["docs/readme.txt"], into: t.path("free"))
        #expect(partial.outputs == ["docs"] && partial.members == ["docs/readme.txt"])
        let c = ZipCommand.extract(archive: fx("store.zip"), members: ["a[1].txt"], into: t.path("free"))
        #expect(c.argv == ["/usr/bin/unzip", "-qq", fx("store.zip").path, "a\\[1\\].txt", "-d", t.path("free").path])
    }

    @Test("M2-AC-16 symlink members are marked unsafe; extract plan skips them")
    func symlinks() throws {
        let e = try ZipReader.entries(of: fx("symlink.zip"))
        #expect(e.map(\.name) == ["ok.txt", "link", "link/pwned.txt", "-o"])
        #expect(e.map(\.isUnsafe) == [false, true, false, true])       // "link" = S_IFLNK; "-o" would be parsed as an unzip option
        let t = try TempDir.make(["free": .folder])
        let p = try ZipPlanner().extract(fx("symlink.zip"), into: t.path("free"))
        #expect(p.skipped.contains(ZipSkipped(name: "link", reason: .unsafe)) && !p.members.contains("link"))
        #expect(p.skipped.contains(ZipSkipped(name: "-o", reason: .unsafe)))
    }

    /// One-entry stored archive with a chosen "version made by" host byte and unix mode `0o120777` (S_IFLNK).
    private func linkZip(host: UInt8, in t: TempDir) throws -> URL {
        func le(_ v: UInt32, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * UInt32($0))) & 0xFF) } }
        let name = Array("l".utf8), data = Array("/etc".utf8)
        let local = le(0x0403_4b50, 4) + le(10, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4)
            + le(4, 4) + le(4, 4) + le(1, 2) + le(0, 2) + name + data
        let cd = le(0x0201_4b50, 4) + [30, host] + le(10, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4)
            + le(4, 4) + le(4, 4) + le(1, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 2)
            + le(0o120777 << 16, 4) + le(0, 4) + name
        let eocd = le(0x0605_4b50, 4) + le(0, 2) + le(0, 2) + le(1, 2) + le(1, 2)
            + le(UInt32(cd.count), 4) + le(UInt32(local.count), 4) + le(0, 2)
        let u = t.path("h\(host).zip")
        try Data(local + cd + eocd).write(to: u)
        return u
    }

    @Test("M2-AC-16 symlink mode is unsafe on every unix-mode host, but not on MS-DOS/HFS", arguments: [UInt8(3), 2, 5, 16, 30, 0, 19])
    func symlinkHosts(host: UInt8) throws {
        let t = try TempDir.make(["x": .folder])
        let e = try ZipReader.entries(of: linkZip(host: host, in: t))
        #expect(e.count == 1 && e[0].isUnsafe == (host != 0 && host != 19))
    }

    @Test("M2-AC-16 NUL in a member name is unsafe")
    func nul() throws {
        let e = try ZipReader.entries(of: fx("nul.zip"))
        #expect(e.count == 2 && e[0].isUnsafe == false && e[1].isUnsafe)
    }

    @Test("M2-AC-17 encrypted members are excluded; all-excluded is a no-op")
    func encrypted() throws {
        let t = try TempDir.make(["free": .folder])
        #expect(throws: CoreError.noOp) { try ZipPlanner().extract(fx("encrypted.zip"), into: t.path("free")) }
    }

    @Test("M2-AC-18 browsing: virtual folders list one level, hide unsafe members, give member paths")
    func browse() throws {
        let all = try ZipReader.entries(of: fx("deflate.zip"))
        let root = ZipBrowser.entries(all, in: "", archive: fx("deflate.zip"), modified: tOld)
        #expect(root.map(\.name) == ["docs", "příloha.txt"] && root[0].kind == .directory)
        let docs = ZipBrowser.entries(all, in: "docs/", archive: fx("deflate.zip"), modified: tOld)
        #expect(docs.map(\.name) == ["readme.txt"] && docs[0].size == 480)
        #expect(ZipBrowser.member(of: docs[0], archive: fx("deflate.zip")) == "docs/readme.txt")
        let unsafe = ZipBrowser.entries(try ZipReader.entries(of: fx("store.zip")), in: "", archive: fx("store.zip"), modified: tOld)
        #expect(unsafe.map(\.name) == ["a.txt"])
    }

    @Test("M2-AC-27 insert plan: policy on clashes, expected members, refuses encrypted and ZIP64; argv; verify")
    func insert() throws {
        let t = try TempDir.make(["new/a.txt": .file("NEW"), "new/z.txt": .file("Z"), "new/dir/f": .file("F")])
        let zip = fx("store.zip")
        let keep = try ZipPlanner().insert([t.path("new/a.txt"), t.path("new/z.txt")], into: zip, policy: .keepBoth)
        #expect(keep.members == ["a 2.txt", "z.txt"] && keep.expected.contains("a.txt") && keep.expected.contains("a 2.txt"))
        let skip = try ZipPlanner().insert([t.path("new/a.txt"), t.path("new/z.txt")], into: zip, policy: .skip)
        #expect(skip.members == ["z.txt"] && skip.operation.topLevel[0].resolution == .skip)
        let rep = try ZipPlanner().insert([t.path("new/a.txt")], into: zip, policy: .replaceAll)
        #expect(rep.members == ["a.txt"] && rep.expected.filter { $0 == "a.txt" }.count == 1)
        let dir = try ZipPlanner().insert([t.path("new/dir")], into: zip, policy: .skip)
        #expect(dir.expected.contains("dir/") && dir.expected.contains("dir/f"))
        #expect(throws: CoreError.unsupportedArchive(fx("encrypted.zip").path)) { try ZipPlanner().insert([t.path("new/z.txt")], into: fx("encrypted.zip"), policy: .skip) }
        #expect(throws: CoreError.unsupportedArchive(fx("zip64.zip").path)) { try ZipPlanner().insert([t.path("new/z.txt")], into: fx("zip64.zip"), policy: .skip) }
        #expect(throws: CoreError.noOp) { try ZipPlanner().insert([t.path("new/a.txt")], into: zip, policy: .skip) }
        let c = ZipCommand.insert(archive: t.path("tmp.zip"), names: ["z.txt"], cwd: t.path("new"))
        #expect(c.argv == ["/usr/bin/zip", "-r", "-y", "-q", t.path("tmp.zip").path, "--", "z.txt"] && c.cwd == t.path("new"))
        #expect(throws: CoreError.verifyFailed(zip.path)) { try keep.verifyInsert(zip) }        // the old archive lacks "a 2.txt"
        #expect(throws: Never.self) { try rep.verifyInsert(zip) }                                // old archive has a.txt: complete
    }
}

@Suite struct ZipExecutorTests {
    func fx(_ n: String) -> URL { ZipTests.fixtures.appendingPathComponent(n) }
    func exec(_ t: TempDir, _ j: Journal? = nil, run: @escaping ZipRunner) -> ZipExecutor {
        ZipExecutor(run: run, trash: FolderTrash(root: t.url), journal: j)
    }
    /// Real `unzip` (present in the Linux test image and on macOS).
    static let realRunner: ZipRunner = { c in
        let p = Process(); p.executableURL = URL(fileURLWithPath: c.executable); p.arguments = c.arguments
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw CoreError.io(path: c.executable, message: "exit \(p.terminationStatus)") }
    }
    static let hasUnzip = FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip")

    @Test("M2-AC-17 create runs through staging and publishes under the planned unique name")
    func create() async throws {
        let t = try TempDir.make(["b.txt": .file("B"), "b.txt.zip": .file("old")])
        let plan = try ZipPlanner().create([t.path("b.txt")], in: t.url)
        let out = await exec(t) { c in
            #expect(c.executable == "/usr/bin/ditto" && c.arguments.last != plan.archive.path)   // staged, not the final name
            try Data("zip".utf8).write(to: URL(fileURLWithPath: c.arguments.last!))
        }.execute(plan)
        #expect(out.status == .completed && out.created == [plan.archive])
        #expect(t.read("b.txt.zip") == "old" && t.read("b.txt 2.zip") == "zip")
    }

    @Test("M2-AC-17 extract moves top-level outputs from staging and never overwrites", .enabled(if: ZipExecutorTests.hasUnzip))
    func extract() async throws {
        let t = try TempDir.make(["out": .folder, "out2": .folder])
        let plan = try ZipPlanner().extract(fx("safe.zip"), into: t.path("out"))
        let out = await exec(t, run: Self.realRunner).execute(plan)
        #expect(out.status == .completed && t.read("out/a.txt") == "stored" && t.read("out/dir/b.txt") == "bee")
        let plan2 = try ZipPlanner().extract(fx("safe.zip"), into: t.path("out2"))
        try "mine".write(to: t.path("out2/a.txt"), atomically: true, encoding: .utf8)     // appears after planning
        let out2 = await exec(t, run: Self.realRunner).execute(plan2)
        #expect(out2.status == .failed && t.read("out2/a.txt") == "mine")
    }

    @Test("M2-AC-27 insert: verified before the original is trashed; failed verify leaves the original untouched")
    func insert() async throws {
        let t = try TempDir.make(["new/z.txt": .file("Z")])
        try FileManager.default.copyItem(at: fx("safe.zip"), to: t.path("my.zip"))
        let original = try Data(contentsOf: t.path("my.zip"))
        let plan = try ZipPlanner().insert([t.path("new/z.txt")], into: t.path("my.zip"), policy: .skip)
        let bad = await exec(t) { _ in }.execute(plan)                                    // tool "succeeds" but adds nothing
        let after = try Data(contentsOf: t.path("my.zip"))
        #expect(bad.status == .failed && after == original)
        let j = try Journal(directory: t.path("j"))
        let good = await exec(t, j) { c in
            #expect(c.executable == "/usr/bin/zip" && c.cwd != nil && c.arguments.contains("z.txt"))
            let target = URL(fileURLWithPath: c.arguments[3])
            try FileManager.default.removeItem(at: target)                                   // test double only
            try FileManager.default.copyItem(at: ZipTests.fixtures.appendingPathComponent("plus.zip"), to: target)
        }.execute(try ZipPlanner().insert([t.path("new/z.txt")], into: t.path("my.zip"), policy: .skip))
        #expect(good.status == .completed && good.trashed == [t.path("my.zip")], "\(String(describing: good.error))")
        let names = try ZipReader.entries(of: t.path("my.zip")).map(\.name)
        #expect(names.contains("z.txt"))
        #expect(FileManager.default.fileExists(atPath: t.path(".Trash/my.zip").path))     // old archive went to the Trash
        let rec = await j.records()
        #expect(rec.count == 1 && rec[0].effects.count == 2)                               // replaced + created: undoable
    }

    @Test("M2-AC-27 insert stages real copies, so nested symlinks stay links and `zip -y` never follows them")
    func insertNestedSymlink() async throws {
        let t = try TempDir.make(["new/d/f.txt": .file("F"), "new/d/l": .symlink("/etc")])
        try FileManager.default.copyItem(at: fx("safe.zip"), to: t.path("my.zip"))
        let plan = try ZipPlanner().insert([t.path("new/d")], into: t.path("my.zip"), policy: .skip)
        let seen = Box()
        _ = await exec(t) { c in
            let d = c.cwd!.appendingPathComponent("d")
            let real = (try FileManager.default.attributesOfItem(atPath: d.path))[.type] as? FileAttributeType == .typeDirectory   // staged folder is a copy, not a link to the source
            seen.set(c.arguments.contains("-y") && real, try FileManager.default.destinationOfSymbolicLink(atPath: d.appendingPathComponent("l").path))
        }.execute(plan)
        #expect(seen.y == true && seen.target == "/etc")
    }
    final class Box: @unchecked Sendable {
        var y: Bool?, target: String?
        func set(_ y: Bool, _ t: String) { self.y = y; target = t }
    }
}
