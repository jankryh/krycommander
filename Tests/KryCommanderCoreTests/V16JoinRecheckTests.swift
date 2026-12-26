import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V16JoinRecheckTests {
    /// Part 1 is 64 KiB, chunks are 16 KiB: the hook fires once, right after the first chunk of part 2 was read.
    enum Change { case rewriteSameSize, truncate }

    static func joinWithChange(_ t: TempDir, _ change: Change, journal: Journal?) async throws -> JoinResult {
        let plan = try V15JoinTests.joinPlan(t)
        let part2 = t.path("dst/photo.zip.002")
        var fired = false
        return await FileJoin.run(plan, provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: journal, chunkSize: 16 << 10, progress: { p in
            guard !fired, p.doneBytes >= (64 << 10) + (16 << 10) else { return }
            fired = true
            switch change {
            case .rewriteSameSize:
                let n = (try? FileMark.of(part2).size) ?? 0
                try? Data(repeating: 0x5A, count: Int(n)).write(to: part2)
                // same size; the modification time is moved so the test does not depend on timestamp granularity
                try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 3600)], ofItemAtPath: part2.path)
            case .truncate:
                try? FileHandle(forWritingTo: part2).truncate(atOffset: 20 << 10)
            }
        })
    }

    static func assertAborted(_ r: JoinResult, _ t: TempDir, _ j: Journal?) async throws {
        #expect(r.outcome.status == .failed)
        #expect(r.outcome.error == .changedSinceReview(t.path("dst/photo.zip.002").path))
        #expect(r.verdict == nil)
        #expect(t.names("out").isEmpty, "no final output")
        #expect(!t.names("out").contains { $0.hasPrefix(".kcjoin-") }, "no staging output")
        #expect(!t.names("dst").contains { $0.hasPrefix(".kcjoin-") }, "no staging next to the parts")
    }

    @Test("V16-AC-13 a part rewritten (same size) while it is read aborts the join without a .sha256; nothing is published")
    func rewriteNoSums() async throws {
        let t = try await V15JoinTests.splitDone()
        try FileManager.default.removeItem(at: t.path("dst/photo.zip.sha256"))
        let j = try Journal(directory: t.path("j"))
        let r = try await Self.joinWithChange(t, .rewriteSameSize, journal: j)
        try await Self.assertAborted(r, t, j)
        let rec = await j.records().first { $0.kind == .join }
        #expect(rec?.effects.isEmpty == true && rec?.status == .failed, "journal ends failed with no effect")
    }

    @Test("V16-AC-13 the same with a valid .sha256")
    func rewriteWithSums() async throws {
        let t = try await V15JoinTests.splitDone()
        #expect(t.exists("dst/photo.zip.sha256"))
        let r = try await Self.joinWithChange(t, .rewriteSameSize, journal: nil)
        try await Self.assertAborted(r, t, nil)
    }

    @Test("V16-AC-13 a part truncated during the read aborts the join")
    func truncated() async throws {
        let t = try await V15JoinTests.splitDone()
        let r = try await Self.joinWithChange(t, .truncate, journal: nil)
        try await Self.assertAborted(r, t, nil)
    }

    @Test("V16-AC-13 the error text is bilingual")
    func message() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let en = try String(contentsOf: root.appendingPathComponent("Resources/en.lproj/Localizable.strings"), encoding: .utf8)
        let cs = try String(contentsOf: root.appendingPathComponent("Resources/cs.lproj/Localizable.strings"), encoding: .utf8)
        #expect(en.contains("\"error.changedSinceReview\" = \"Changed since review") && cs.contains("\"error.changedSinceReview\" = \"Změněno od kontroly"))
    }

    @Test("V16-AC-13 unchanged parts keep the 1.5 verdict")
    func unchanged() async throws {
        let t = try await V15JoinTests.splitDone()
        let r = await FileJoin.run(try V15JoinTests.joinPlan(t), provider: PortableDigestProvider(), trash: FolderTrash(root: t.url), journal: nil, chunkSize: 16 << 10)
        #expect(r.verdict == .verified && r.outcome.status == .completed && t.names("out") == ["photo.zip"])
    }

    @Test("V16-AC-14 a part that is a symlink is refused at plan time")
    func symlinkPart() async throws {
        let t = try await V15JoinTests.splitDone()
        let p2 = t.path("dst/photo.zip.002"), real = t.path("dst/real.bin")
        try FileManager.default.moveItem(at: p2, to: real)
        try FileManager.default.createSymbolicLink(at: p2, withDestinationURL: real)
        #expect(throws: CoreError.invalidJoin("photo.zip.002")) { _ = try V15JoinTests.joinPlan(t) }
        // regular parts plan as before
        let t2 = try await V15JoinTests.splitDone()
        #expect(try V15JoinTests.joinPlan(t2).parts.count == 4)
    }
}
