import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15SplitTests {
    static let kib: Int64 = 1 << 10, mib: Int64 = 1 << 20
    /// 200 KiB of a non-repeating pattern: parts of 64 KiB → 4 parts, the last 8 KiB.
    static func data(_ n: Int = 200 << 10) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }) }
    static func make(_ d: Data = data()) throws -> TempDir {
        let t = try TempDir.make(["dst": .folder, "j": .folder, "src": .folder])
        try d.write(to: t.path("src/photo.zip")); return t
    }
    static func hex(_ d: Data) -> String {
        var h = PortableSHA256(); d.withUnsafeBytes { h.update($0) }; return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func splitPlan(_ t: TempDir, part: Int64 = 64 << 10) throws -> SplitPlan {
        let src = t.path("src/photo.zip")
        return try FileSplit.plan(source: src, size: try FileMark.of(src).size, partSize: part, destination: t.path("dst"), mark: try FileMark.of(src))
    }

    @Test("V15-AC-37 10 MiB with 3 MiB parts: .001…004, the last 1 MiB; names; limits; an existing name is a conflict")
    func plan() throws {
        let src = URL(fileURLWithPath: "/s/photo.zip"), dst = URL(fileURLWithPath: "/d")
        let p = try FileSplit.plan(source: src, size: 10 * Self.mib, partSize: 3 * Self.mib, destination: dst, exists: { _ in false })
        #expect(p.parts.map(\.url.lastPathComponent) == ["photo.zip.001", "photo.zip.002", "photo.zip.003", "photo.zip.004"])
        #expect(p.parts.map(\.size) == [3 * Self.mib, 3 * Self.mib, 3 * Self.mib, Self.mib])
        #expect(p.checksum.lastPathComponent == "photo.zip.sha256" && p.conflicts.isEmpty && p.operation.kind == .split)
        #expect(throws: CoreError.invalidSplit("photo.zip")) { _ = try FileSplit.plan(source: src, size: 10 * Self.mib, partSize: 64 * Self.kib - 1, destination: dst, exists: { _ in false }) }
        _ = try FileSplit.plan(source: src, size: 999 * 64 * Self.kib, partSize: 64 * Self.kib, destination: dst, exists: { _ in false })
        #expect(throws: CoreError.invalidSplit("photo.zip")) { _ = try FileSplit.plan(source: src, size: 999 * 64 * Self.kib + 1, partSize: 64 * Self.kib, destination: dst, exists: { _ in false }) }
        #expect(throws: CoreError.invalidSplit("photo.zip")) { _ = try FileSplit.plan(source: src, size: 64 * Self.kib, partSize: 64 * Self.kib, destination: dst, exists: { _ in false }) }
        let c = try FileSplit.plan(source: src, size: 10 * Self.mib, partSize: 3 * Self.mib, destination: dst, exists: { $0.lastPathComponent == "photo.zip.002" || $0.lastPathComponent == "photo.zip.sha256" })
        #expect(c.conflicts == ["photo.zip.002", "photo.zip.sha256"])
        #expect(SplitPreset.fat32.bytes == (4 << 30) - 1 && SplitPreset.parse("1.5 MB") == 3 * Self.mib / 2 && SplitPreset.parse("2g") == 2 << 30 && SplitPreset.parse("500") == 500 && SplitPreset.parse("0") == nil && SplitPreset.parse("x") == nil)
    }

    @Test("V15-AC-38 parts concatenate to the source; the .sha256 holds the digest and name; journal .created per part; undo trashes all")
    func run() async throws {
        let d = Self.data(), t = try Self.make(d)
        let j = try Journal(directory: t.path("j")), tr = FolderTrash(root: t.url)
        let o = await FileSplit.run(try Self.splitPlan(t), provider: PortableDigestProvider(), trash: tr, journal: j, chunkSize: 16 << 10)
        #expect(o.status == .completed && o.created.count == 5)
        var joined = Data()
        for i in 1...4 { joined += try Data(contentsOf: t.path("dst/" + FileSplit.partName("photo.zip", i))) }
        #expect(joined == d)
        #expect(t.read("dst/photo.zip.sha256") == Self.hex(d) + "  photo.zip\n")
        let rec = try #require(await j.records().first)
        #expect(rec.kind == .split && rec.status == .completed && rec.effects.count == 5)
        let plan = try UndoPlanner().plan(undo: rec, all: await j.records())
        _ = await UndoExecutor(trash: tr, journal: j).run(plan)
        #expect(t.names("dst").isEmpty)
    }

    @Test("V15-AC-38 create-exclusive: a racing file is never overwritten; cancel trashes the half part, keeps finished parts journaled, writes no sums")
    func exclusiveAndCancel() async throws {
        let t = try Self.make()
        let plan = try Self.splitPlan(t)
        try "mine".write(to: t.path("dst/photo.zip.003"), atomically: true, encoding: .utf8)   // appears after the review
        let racing = SplitPlan(operation: plan.operation, source: plan.source, sourceMark: plan.sourceMark, partSize: plan.partSize, parts: plan.parts, checksum: plan.checksum, conflicts: [])
        let j = try Journal(directory: t.path("j")), tr = FolderTrash(root: t.url)
        let o = await FileSplit.run(racing, provider: PortableDigestProvider(), trash: tr, journal: j)
        #expect(o.status == .failed && o.error == .alreadyExists(t.path("dst/photo.zip.003").path) && t.read("dst/photo.zip.003") == "mine")
        #expect(!t.exists("dst/photo.zip.sha256"))

        let t2 = try Self.make(), plan2 = try Self.splitPlan(t2)
        let j2 = try Journal(directory: t2.path("j")), tr2 = FolderTrash(root: t2.url)
        var polls = 0   // chunks of 16 KiB: part 1 = 4 chunks, so the stop lands inside part 2
        let c = await FileSplit.run(plan2, provider: PortableDigestProvider(), trash: tr2, journal: j2, chunkSize: 16 << 10, shouldStop: { polls += 1; return polls > 7 })
        #expect(c.status == .cancelled && c.partial.map(\.lastPathComponent) == ["photo.zip.002"] && c.created.map(\.lastPathComponent) == ["photo.zip.001"])
        #expect(t2.names("dst") == ["photo.zip.001"] && !t2.exists("dst/photo.zip.sha256"))
        let rec = try #require(await j2.records().first)
        #expect(rec.effects.count == 1, "only the finished part is journaled as created")
        #expect(tr2.calls.flatMap { $0 }.map(\.lastPathComponent) == ["photo.zip.002"])
    }

    @Test("V15-AC-38 a source that changed since review fails before anything is written")
    func sourceChanged() async throws {
        let t = try Self.make(), plan = try Self.splitPlan(t)
        try Data("different".utf8).write(to: t.path("src/photo.zip"))
        let o = await FileSplit.run(plan, provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: nil)
        #expect(o.status == .failed && t.names("dst").isEmpty)
    }
}

@Suite struct V15JoinTests {
    static func splitDone(_ d: Data = V15SplitTests.data()) async throws -> TempDir {
        let t = try V15SplitTests.make(d)
        _ = await FileSplit.run(try V15SplitTests.splitPlan(t), provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: nil)
        try FileManager.default.createDirectory(at: t.path("out"), withIntermediateDirectories: true)
        return t
    }
    static func joinPlan(_ t: TempDir, first: String = "dst/photo.zip.001", existing: Set<String> = []) throws -> JoinPlan {
        try FileJoin.plan(first: t.path(first), destination: t.path("out"), existing: existing)
    }

    @Test("V15-AC-39 discover: .001 finds .002…N up to the gap; .002 chosen, a single .001 and a hole are invalidJoin")
    func discover() throws {
        let base = URL(fileURLWithPath: "/p/a.zip")
        func ex(_ ns: [Int]) -> (URL) -> Bool { let s = Set(ns.map { "a.zip." + String(format: "%03d", $0) }); return { s.contains($0.lastPathComponent) } }
        #expect(try FileJoin.discover(base.appendingPathExtension("001"), exists: ex([1, 2, 3])).map(\.lastPathComponent) == ["a.zip.001", "a.zip.002", "a.zip.003"])
        #expect(throws: CoreError.invalidJoin("a.zip.002")) { _ = try FileJoin.discover(base.appendingPathExtension("002"), exists: ex([1, 2, 3])) }
        #expect(throws: CoreError.invalidJoin("a.zip.001")) { _ = try FileJoin.discover(base.appendingPathExtension("001"), exists: ex([1])) }
        #expect(throws: CoreError.invalidJoin("a.zip.003")) { _ = try FileJoin.discover(base.appendingPathExtension("001"), exists: ex([1, 2, 4])) }
        #expect(throws: CoreError.invalidJoin(".001")) { _ = try FileJoin.discover(URL(fileURLWithPath: "/p/.001"), exists: ex([1, 2])) }
    }

    @Test("V15-AC-39 join recreates the source byte for byte and says verified; keep-both when the name is taken; undo trashes the output")
    func joinVerified() async throws {
        let d = V15SplitTests.data(), t = try await Self.splitDone(d)
        let j = try Journal(directory: t.path("j")), tr = FolderTrash(root: t.url)
        let plan = try Self.joinPlan(t)
        #expect(plan.output.lastPathComponent == "photo.zip" && plan.sums?.lastPathComponent == "photo.zip.sha256")
        let r = await FileJoin.run(plan, provider: PortableDigestProvider(), trash: tr, journal: j, chunkSize: 16 << 10)
        #expect(r.verdict == .verified && r.outcome.status == .completed)
        #expect(try Data(contentsOf: t.path("out/photo.zip")) == d && t.names("out") == ["photo.zip"], "no staging file left")
        #expect(try Self.joinPlan(t, existing: ["photo.zip"]).output.lastPathComponent == "photo 2.zip")
        let rec = try #require(await j.records().first { $0.kind == .join })
        _ = await UndoExecutor(trash: tr, journal: j).run(try UndoPlanner().plan(undo: rec, all: await j.records()))
        #expect(t.names("out").isEmpty)
    }

    @Test("V15-AC-39 a part changed after the checksum: mismatch publishes nothing; no sums file: not verified but published")
    func mismatchAndUnverified() async throws {
        let t = try await Self.splitDone()
        let plan = try Self.joinPlan(t)
        var bytes = try Data(contentsOf: t.path("dst/photo.zip.002")); bytes[5] ^= 0xFF
        try bytes.write(to: t.path("dst/photo.zip.002"))   // same size, content differs; the marks are taken after this
        let marked = try Self.joinPlan(t)
        let r = await FileJoin.run(marked, provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: nil)
        #expect(r.verdict == .mismatch && r.outcome.status == .failed && r.outcome.error == .verifyFailed("photo.zip"))
        #expect(t.names("out").isEmpty, "the join checksum is verified before the output is published, and the staging file is gone")
        _ = plan

        let t2 = try await Self.splitDone()
        try FileManager.default.removeItem(at: t2.path("dst/photo.zip.sha256"))
        let r2 = await FileJoin.run(try Self.joinPlan(t2), provider: PortableDigestProvider(), trash: FolderTrash(root: t2.url), journal: nil)
        #expect(r2.verdict == .notVerified && r2.outcome.status == .completed && t2.exists("out/photo.zip"))
    }

    @Test("V15-AC-39 a part changed since review fails the job before writing; cancel leaves no output and no journaled create")
    func changedAndCancel() async throws {
        let t = try await Self.splitDone(), plan = try Self.joinPlan(t)
        try Data("x".utf8).write(to: t.path("dst/photo.zip.003"))
        let r = await FileJoin.run(plan, provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: nil)
        #expect(r.outcome.status == .failed && r.outcome.error == .changedSinceReview(t.path("dst/photo.zip.003").path) && t.names("out").isEmpty)

        let t2 = try await Self.splitDone(), j = try Journal(directory: t2.path("j"))
        var polls = 0
        let c = await FileJoin.run(try Self.joinPlan(t2), provider: PortableDigestProvider(), trash: FolderTrash(root: t2.url), journal: j, chunkSize: 16 << 10, shouldStop: { polls += 1; return polls > 6 })
        #expect(c.outcome.status == .cancelled && t2.names("out").isEmpty)
        let rec = try #require(await j.records().first { $0.kind == .join })
        #expect(rec.effects.isEmpty)
    }
}
