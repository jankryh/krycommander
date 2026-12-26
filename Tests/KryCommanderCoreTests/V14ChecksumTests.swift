import Testing
import Foundation
@testable import KryCommanderCore

/// Stand-in for the app's CryptoKit provider: SHA-1 / MD5 become a recognisable fake digest of the right length.
struct FakeProvider: DigestProvider {
    struct H: DigestHasher {
        var n = 0
        let len: Int
        init(len: Int) { self.len = len }
        mutating func update(_ b: UnsafeRawBufferPointer) { n += b.count }
        mutating func finalize() -> [UInt8] { [UInt8](repeating: UInt8(n & 0xFF), count: len / 2) }
    }
    func hasher(_ a: ChecksumAlgorithm) throws(CoreError) -> any DigestHasher {
        a == .sha256 ? PortableSHA256() : H(len: a.hexLength)
    }
}

func hexOf(_ d: [UInt8]) -> String { d.map { String(format: "%02x", $0) }.joined() }
func sha256(_ data: Data, chunks: [Int]? = nil) -> String {
    var h = PortableSHA256(); var i = 0, k = 0
    while i < data.count {
        let n = min(chunks.map { $0[k % $0.count] } ?? data.count, data.count - i); k += 1
        data.subdata(in: i..<i + n).withUnsafeBytes { h.update($0) }; i += n
    }
    return hexOf(h.finalize())
}

@Suite struct V14ChecksumTests {
    @Test("V14-AC-41 PortableSHA256 NIST vectors; any chunking gives the one-shot digest; padding edge lengths")
    func nist() {
        #expect(sha256(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(sha256(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(sha256(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        let million = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
        #expect(sha256(million) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        #expect(sha256(million, chunks: [1, 63, 64, 65, 1000, 7, 4096]) == sha256(million))
        // lengths around the 55/56/63/64 padding boundary (digests from `sha256sum` of n × "a")
        let known: [Int: String] = [
            55: "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318",
            56: "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a",
            64: "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb",
        ]
        for (n, want) in known { #expect(sha256(Data(repeating: UInt8(ascii: "a"), count: n)) == want, "\(n)") }
    }

    final class Counter: @unchecked Sendable { var reads = 0, opened: [String] = [] }
    struct CountingReader: ChunkReader {
        let c: Counter
        func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
            c.reads += 1; c.opened.append(url.lastPathComponent)
            return try FileChunkReader().read(url, offset: offset, length: length)
        }
    }

    @Test("V14-AC-42 compute: lowercase hex, progress per chunk, cancellation, placeholder not opened, SHA-1/MD5 only via the injected provider")
    func compute() throws {
        let t = try TempDir.make(["f.txt": .file("abc"), "big.bin": .bytes(Checksum.chunkSize * 2 + 5)])
        let c = Counter()
        #expect(try Checksum.compute(t.path("f.txt"), reader: CountingReader(c: c), isPlaceholder: { _ in false }) == .hex("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        var chunks: [Int64] = []
        _ = try Checksum.compute(t.path("big.bin"), isPlaceholder: { _ in false }, progress: { chunks.append($0) })
        #expect(chunks == [Int64(Checksum.chunkSize), Int64(Checksum.chunkSize), 5])
        var polls = 0
        #expect(throws: CancellationError.self) { try Checksum.compute(t.path("big.bin"), isPlaceholder: { _ in false }, shouldStop: { polls += 1; return polls > 1 }) }
        let c2 = Counter()
        #expect(try Checksum.compute(t.path("f.txt"), reader: CountingReader(c: c2), isPlaceholder: { _ in true }) == .notDownloaded && c2.reads == 0)
        #expect(throws: CoreError.unsupported("sha1")) { try Checksum.compute(t.path("f.txt"), algorithm: .sha1, isPlaceholder: { _ in false }) }
        #expect(throws: CoreError.unsupported("md5")) { try Checksum.compute(t.path("f.txt"), algorithm: .md5, isPlaceholder: { _ in false }) }
        #expect(try Checksum.compute(t.path("f.txt"), algorithm: .md5, provider: FakeProvider(), isPlaceholder: { _ in false }) == .hex(String(repeating: "03", count: 16)))
        #expect(try Checksum.compute(t.path("f.txt"), algorithm: .sha1, provider: FakeProvider(), isPlaceholder: { _ in false }) == .hex(String(repeating: "03", count: 20)))
        let empty = try TempDir.make(["e": .file("")])
        #expect(try Checksum.compute(empty.path("e"), isPlaceholder: { _ in false }) == .hex("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"))
    }

    @Test("V14-AC-43 render order and format, GNU escapes, names for one file / several / taken; saving goes through the planner and undoes")
    func renderAndSave() async throws {
        let text = ChecksumFile.render([("b.txt", "AB" + String(repeating: "0", count: 62)), ("a/x.txt", String(repeating: "1", count: 64))], algorithm: .sha256)
        #expect(text == String(repeating: "1", count: 64) + "  a/x.txt\n" + "ab" + String(repeating: "0", count: 62) + "  b.txt\n")
        let esc = ChecksumFile.render([("we\\ird\nname", String(repeating: "2", count: 64))], algorithm: .sha256)
        #expect(esc == "\\" + String(repeating: "2", count: 64) + "  we\\\\ird\\nname\n")
        #expect(ChecksumFile.parse(esc, fileName: "x.sha256").entries.map(\.path) == ["we\\ird\nname"])
        #expect(ChecksumFile.name(forTargets: ["a.txt"], folderName: "Fotky", algorithm: .sha256, existing: []) == "a.txt.sha256")
        #expect(ChecksumFile.name(forTargets: ["a", "b"], folderName: "Fotky", algorithm: .sha256, existing: []) == "Fotky.sha256")
        #expect(ChecksumFile.name(forTargets: ["a", "b"], folderName: "Fotky", algorithm: .sha256, existing: ["Fotky.sha256"]) == "Fotky 2.sha256")
        #expect(ChecksumFile.name(forTargets: ["a"], folderName: "F", algorithm: .md5, existing: []) == "a.md5")

        let t = try TempDir.make(["Fotky/a.txt": .file("abc")])
        let folder = t.path("Fotky")
        let name = ChecksumFile.fileName(for: [t.path("Fotky/a.txt")], in: folder, algorithm: .sha256)
        let plan = try Planner().publish(checksumText: text, name: name, into: folder, staging: t.path("stage"))
        #expect(plan.kind == .copy && plan.topLevel.count == 1 && plan.topLevel[0].destination.lastPathComponent == "a.txt.sha256")
        let journal = try Journal(directory: t.path("journal"))
        #expect(await Executor(trash: FolderTrash(root: t.url), journal: journal).run(plan) { _ in }.status == .completed)
        #expect(t.read("Fotky/a.txt.sha256") == text)
        let rec = try #require(await journal.records().last)
        #expect(rec.effects.contains { if case .created = $0 { true } else { false } })
        // no silent overwrite: the same name again is a conflict
        #expect(throws: CoreError.self) { try Planner().publish(checksumText: "x", name: name, into: folder, staging: t.path("stage2")) }
        #expect(t.read("Fotky/a.txt.sha256") == text)
        let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
        #expect(await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(undo).completed)
        #expect(!t.exists("Fotky/a.txt.sha256"))
    }

    static let h = String(repeating: "a", count: 64)

    @Test("V14-AC-44 parse: GNU, binary marker, BSD, algorithm from extension or hex length, blank/comment/CRLF, malformed line numbers")
    func parse() {
        let md5 = String(repeating: "b", count: 32), sha1 = String(repeating: "c", count: 40)
        let p = ChecksumFile.parse("\(Self.h)  a.txt\r\n\n# note\n\(Self.h) *dir/b.bin\nSHA256 (c d.txt) = \(Self.h.uppercased())\n", fileName: "sums.sha256")
        #expect(p.algorithm == .sha256 && p.entries.map(\.path) == ["a.txt", "dir/b.bin", "c d.txt"] && p.entries.map(\.line) == [1, 4, 5])
        #expect(p.entries.allSatisfy { !$0.unsafe && $0.hex == Self.h } && p.malformed.isEmpty)
        #expect(ChecksumFile.parse("\(md5)  x\n", fileName: "SUMS").algorithm == .md5)
        #expect(ChecksumFile.parse("\(sha1)  x\n", fileName: "SUMS").algorithm == .sha1)
        #expect(ChecksumFile.parse("\(md5)  x\n", fileName: "x.MD5").algorithm == .md5)
        let bad = ChecksumFile.parse("\(Self.h)  ok\nnot a sum line\n\(Self.h)\n\(md5)  wrong-length\n\(Self.h)\tx\n\(Self.h) x\n", fileName: "s.sha256")
        #expect(bad.entries.map(\.path) == ["ok"] && bad.malformed == [2, 3, 4, 5, 6])
        #expect(ChecksumFile.parse("\u{FEFF}\(Self.h)  bom.txt\n", fileName: "s.sha256").entries.map(\.path) == ["bom.txt"])   // a BOM does not break line 1
        #expect(ChecksumFile.parse("", fileName: "s.sha256").entries.isEmpty)
        #expect(ChecksumFile.parse("\(Self.h)  " + String(repeating: "x", count: 5000) + "\n", fileName: "s.sha256").malformed == [1])
        // hostile paths are marked, never dropped silently
        let hostile = ["/etc/passwd", "../x", "a/../../x", "a/..", "~/x", "C:\\x"]
        let u = ChecksumFile.parse(hostile.map { "\(Self.h)  \($0)\n" }.joined(), fileName: "s.sha256")
        #expect(u.entries.count == hostile.count && u.entries.allSatisfy(\.unsafe))
        #expect(ChecksumFile.parse("\(Self.h)  ..a/b..c/..d\n", fileName: "s.sha256").entries.first?.unsafe == false)
    }

    @Test("V14-AC-45 verify: pass, fail, missing, notDownloaded, unsafePath (incl. symlink escape); summary uses plural keys")
    func verify() throws {
        let t = try TempDir.make(["d/ok.txt": .file("abc"), "d/bad.txt": .file("zzz"), "d/sub/n.txt": .file("abc"), "d/cloud.txt": .file("abc"),
                                  "outside.txt": .file("abc")])
        try t.add("d/escape", .symlink(t.path("outside.txt").path))
        try t.add("d/dirlink", .symlink(t.url.path))
        let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let lines = ["\(abc)  ok.txt", "\(abc) *bad.txt", "\(abc)  gone.txt", "\(abc)  sub/n.txt", "\(abc)  cloud.txt", "\(abc)  ../outside.txt",
                     "\(abc)  /etc/hostname", "\(abc)  escape", "\(abc)  dirlink/outside.txt", "\(abc)  sub"]
        try (lines.joined(separator: "\r\n") + "\r\n").write(to: t.path("d/SUMS.sha256"), atomically: true, encoding: .utf8)
        let r = try ChecksumVerify.run(t.path("d/SUMS.sha256"), isPlaceholder: { $0.lastPathComponent == "cloud.txt" })
        #expect(r.rows.map(\.status) == [.pass, .fail, .missing, .pass, .notDownloaded, .unsafePath, .unsafePath, .unsafePath, .unsafePath, .missing])
        #expect(r.count(.pass) == 2 && r.count(.unsafePath) == 4 && !r.allPassed && r.algorithm == .sha256)
        // an escaped file is never opened
        let c = Counter()
        _ = try ChecksumVerify.run(t.path("d/SUMS.sha256"), reader: CountingReader(c: c), isPlaceholder: { $0.lastPathComponent == "cloud.txt" })
        #expect(!c.opened.contains("outside.txt") && Set(c.opened) == ["ok.txt", "bad.txt", "n.txt"])
        let en = r.summary(locale: Locale(identifier: "en")).map(\.key), cs = r.summary(locale: Locale(identifier: "cs")).map(\.key)
        #expect(en == ["checksum.sum.pass.many", "checksum.sum.fail.one", "checksum.sum.missing.many", "checksum.sum.notDownloaded.one", "checksum.sum.unsafe.many"])
        #expect(cs.first == "checksum.sum.pass.few")
        try "\(abc)  ok.txt\n".write(to: t.path("d/ok.sha256"), atomically: true, encoding: .utf8)
        #expect(try ChecksumVerify.run(t.path("d/ok.sha256"), isPlaceholder: { _ in false }).allPassed)
        // a placeholder sums file is refused before it is read (reading would download it)
        let c2 = Counter()
        #expect(throws: CoreError.unsupported("ok.sha256")) {
            try ChecksumVerify.run(t.path("d/ok.sha256"), reader: CountingReader(c: c2), isPlaceholder: { $0.lastPathComponent == "ok.sha256" })
        }
        #expect(c2.opened.isEmpty)
        try "".write(to: t.path("d/empty.sha256"), atomically: true, encoding: .utf8)
        #expect(try !ChecksumVerify.run(t.path("d/empty.sha256"), isPlaceholder: { _ in false }).allPassed)
        #expect(throws: CoreError.self) { try ChecksumVerify.run(t.path("d/nope.sha256"), isPlaceholder: { _ in false }) }
    }

    @Test("V14-AC-45 collect walks folders iteratively without following symlinks; compute(files:) reports progress and rows")
    func collectAndRun() throws {
        let t = try TempDir.make(["d/a.txt": .file("abc"), "d/s/b.txt": .file("abc"), "other.txt": .file("x")])
        try t.add("d/loop", .symlink(t.path("d").path))
        let files = try Checksum.collect([t.path("d")], base: t.path("d"))
        #expect(files.map(\.path) == ["a.txt", "s/b.txt"])
        var last: (Int64, Int64) = (0, 0)
        let rows = try Checksum.compute(files: files, algorithm: .sha256, provider: PortableDigestProvider(), isPlaceholder: { _ in false }, progress: { last = ($0, $1) })
        #expect(rows.count == 2 && last == (6, 6))
        #expect(rows.allSatisfy { if case .digest(let h) = $0.status { h.hasPrefix("ba7816") } else { false } })
        #expect(throws: CoreError.unsupported("md5")) { try Checksum.compute(files: files, algorithm: .md5, provider: PortableDigestProvider(), isPlaceholder: { _ in false }) }
    }
}
