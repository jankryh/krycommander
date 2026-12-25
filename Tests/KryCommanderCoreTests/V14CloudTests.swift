import Testing
import Foundation
@testable import KryCommanderCore

/// Records every file a Core reader opens, so a test can prove a placeholder was never touched.
final class OpenLog: ChunkReader, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var names: [String] = []
    var opened: [String] { lock.withLock { names } }
    func read(_ url: URL, offset: Int64, length: Int) throws -> Data {
        lock.withLock { names.append(url.lastPathComponent) }
        return try FileChunkReader().read(url, offset: offset, length: length)
    }
}

@Suite struct V14CloudTests {
    typealias F = CloudFacts
    @Test("V14-AC-52 every combination of facts maps to one state; legacy stub is notDownloaded; mayRead only false for notDownloaded/downloading")
    func states() {
        #expect(CloudState.from(F()) == .local)
        #expect(CloudState.from(F(isUbiquitous: false, status: .notDownloaded)) == .local)
        #expect(CloudState.from(F(isUbiquitous: true, status: .current, isUploaded: true)) == .downloaded)
        #expect(CloudState.from(F(isUbiquitous: true, status: .downloaded, isUploaded: true)) == .downloaded)
        #expect(CloudState.from(F(isUbiquitous: true, status: .notDownloaded)) == .notDownloaded)
        #expect(CloudState.from(F(isUbiquitous: true, status: .notDownloaded, isDownloading: true)) == .downloading)
        #expect(CloudState.from(F(isUbiquitous: true, status: .current, isUploading: true, isUploaded: true)) == .uploading)
        #expect(CloudState.from(F(isUbiquitous: true, status: .current, isUploaded: false)) == .uploading)
        // unknown fails closed (B1): no status → not downloaded, never readable; unknown upload state → not evictable
        let unknown = CloudState.from(F(isUbiquitous: true, status: nil))
        #expect(unknown == .notDownloaded && !unknown.mayRead && !unknown.mayEvict)
        #expect(CloudState.from(F(isUbiquitous: true, status: nil, isDownloading: true)) == .downloading)
        let noUpload = CloudState.from(F(isUbiquitous: true, status: .current))
        #expect(noUpload == .uploading && !noUpload.mayEvict)
        #expect(CloudState.from(F(), name: ".big.pdf.icloud") == .notDownloaded)
        #expect(CloudState.from(F(isDownloading: true), name: ".big.pdf.icloud") == .downloading)
        #expect(CloudState.from(F(), name: ".icloud") == .local && CloudState.from(F(), name: "x.icloud") == .local)
        let readable = CloudState.allCases.filter(\.mayRead)
        #expect(Set(readable) == [.local, .downloaded, .uploading])
    }

    @Test("V14-AC-53 Download Now only for notDownloaded; Remove Download only for downloaded; mixed targets act on the allowed ones only")
    func actions() {
        #expect(CloudActions.available(for: [.local]).isEmpty)
        #expect(CloudActions.available(for: [.notDownloaded]) == [.download])
        #expect(CloudActions.available(for: [.downloaded]) == [.evict])
        for s in [CloudState.downloading, .uploading, .local] { #expect(CloudActions.available(for: [s]).isEmpty) }   // evict refused unless fully uploaded
        #expect(CloudActions.available(for: [.notDownloaded, .downloaded]) == [.download, .evict])
        #expect(CloudActions.available(for: []).isEmpty)
        let items: [(url: URL, state: CloudState)] = [(URL(fileURLWithPath: "/a"), .downloaded), (URL(fileURLWithPath: "/b"), .uploading),
                                                      (URL(fileURLWithPath: "/c"), .notDownloaded), (URL(fileURLWithPath: "/d"), .local)]
        #expect(CloudActions.targets(.evict, in: items).map(\.path) == ["/a"])
        #expect(CloudActions.targets(.download, in: items).map(\.path) == ["/c"])
    }

    /// One shared closure from the app's facts reader, as the app builds it.
    static func guardFor(_ cloud: Set<String>) -> @Sendable (URL) -> Bool {
        CloudPlaceholder.isPlaceholder { url in
            cloud.contains(url.lastPathComponent) ? F(isUbiquitous: true, status: .notDownloaded) : F()
        }
    }

    @Test("V14-AC-54 ContentSearch, FileCompare, HexPager, Checksum and ChecksumVerify never open an item the shared predicate refuses")
    func guardEverywhere() async throws {
        let t = try TempDir.make(["d/cloud.txt": .file("needle"), "d/ok.txt": .file("needle"), "d/SUMS.sha256": .file(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  cloud.txt\n09881f6ed93360a2f6ad81f435a8ca51ca4575d0f954f197ff8f7d16c6565562  ok.txt\n")])
        let isP = Self.guardFor(["cloud.txt"])

        let search = OpenLog()
        _ = try ContentSearch.walk(root: t.path("d"), spec: ContentSearchSpec(text: "needle"), reader: search, isPlaceholder: isP, shouldStop: { false }, emit: { _ in })
        #expect(!search.opened.contains("cloud.txt") && search.opened.contains("ok.txt"))

        let cmp = OpenLog()
        #expect(try await FileCompare.prepare(left: t.path("d/cloud.txt"), right: t.path("d/ok.txt"), reader: cmp, isPlaceholder: isP) == .notDownloaded)
        #expect(cmp.opened.isEmpty)

        let hex = OpenLog(), url = t.path("d/cloud.txt")
        let pager = HexPager(size: 6, isPlaceholder: isP(url)) { o, n in try hex.read(url, offset: o, length: n) }
        let r0 = try pager.row(0), r1 = try HexPager(size: 6, isPlaceholder: false) { _, _ in Data(repeating: 65, count: 6) }.row(0)
        #expect(pager.rowCount == 0 && r0 == nil && r1 != nil && hex.opened.isEmpty)
        let okHex = HexPager(size: 6, isPlaceholder: isP(t.path("d/ok.txt"))) { o, n in try hex.read(t.path("d/ok.txt"), offset: o, length: n) }
        let okRow = try okHex.row(0)
        #expect(okHex.rowCount == 1 && okRow != nil)

        let sum = OpenLog()
        #expect(try Checksum.compute(t.path("d/cloud.txt"), reader: sum, isPlaceholder: isP) == .notDownloaded && sum.opened.isEmpty)
        let ver = OpenLog()
        let rep = try ChecksumVerify.run(t.path("d/SUMS.sha256"), reader: ver, isPlaceholder: isP)
        #expect(rep.rows.map(\.status) == [.notDownloaded, .pass] && !ver.opened.contains("cloud.txt"))
    }

    @Test("V14-AC-57 (part D) cloudDownload and cloudEvict are registered with slash names; their keys exist in en and cs")
    func commands() throws {
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for (id, slash) in [("cloudDownload", "download"), ("cloudEvict", "evict")] {
            let c = try #require(CommandRegistry.byID(id))
            #expect(c.slash == slash && en.contains(c.titleKey) && cs.contains(c.titleKey) && en.contains("menu." + id) && cs.contains("menu." + id))
        }
        for s in CloudState.allCases where s != .local { #expect(en.contains("cloud.state.\(s.rawValue)") && cs.contains("cloud.state.\(s.rawValue)")) }
    }

    @Test("V14-AC-54 the predicate reads a legacy .name.icloud stub as a placeholder without any facts")
    func legacyStub() {
        let isP = CloudPlaceholder.isPlaceholder { _ in CloudFacts() }
        #expect(isP(URL(fileURLWithPath: "/x/.big.pdf.icloud")) && !isP(URL(fileURLWithPath: "/x/big.pdf")))
    }
}

@Suite struct V14GuardReadersTests {
    @Test("B2 FolderCompare byContent never opens a placeholder; the pair is never .equal by content")
    func compareSkipsPlaceholder() async throws {
        let t = try TempDir.make(["L/c.txt": .file("same"), "R/c.txt": .file("same"), "L/o.txt": .file("same"), "R/o.txt": .file("same")])
        var o = CompareOptions(); o.byContent = true; o.ignoreDate = false; o.tolerance = -1   // date rule never says equal
        let log = OpenLog()
        let r = try await FolderCompare.compare(left: t.path("L"), right: t.path("R"), options: o,
                                                isPlaceholder: { $0.lastPathComponent == "c.txt" && $0.path.contains("/R/") }, reader: log)
        #expect(!log.opened.contains("c.txt") && log.opened.contains("o.txt"))
        #expect(r.rows.first { $0.relativePath == "c.txt" }?.status == .different && r.rows.first { $0.relativePath == "o.txt" }?.status == .equal)
    }

    @Test("B2 AITools grep skips a placeholder, read_file refuses it")
    func aiToolsSkipPlaceholder() throws {
        let t = try TempDir.make(["r/cloud.txt": .file("needle"), "r/ok.txt": .file("needle")])
        let root = t.path("r").resolvingSymlinksInPath()
        let tb = AIToolbox(isPlaceholder: { $0.lastPathComponent == "cloud.txt" }, roots: [root])
        let g = tb.call(name: "grep", arguments: AIToolsTests.args(["path": root.path, "text": "needle"]))
        #expect(g.contains("ok.txt") && !g.contains("cloud.txt"))
        let r = tb.call(name: "read_file", arguments: AIToolsTests.args(["file": root.appendingPathComponent("cloud.txt").path]))
        #expect(r.contains("not downloaded (iCloud)"))
        #expect(tb.call(name: "read_file", arguments: AIToolsTests.args(["file": root.appendingPathComponent("ok.txt").path])).contains("needle"))
    }
}
