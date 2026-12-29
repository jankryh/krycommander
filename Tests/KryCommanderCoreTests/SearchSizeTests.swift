import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct SearchSizeTests {
    func collect(_ s: AsyncThrowingStream<SearchEvent, any Error>) async throws -> (names: [String], truncated: Bool) {
        var out: [String] = [], t = false
        for try await e in s { switch e { case .hit(let h): out.append(h.url.lastPathComponent); case .truncated: t = true } }
        return (out, t)
    }

    @Test("M2-AC-10 search: recursive, case/diacritic-insensitive, glob, no symlink follow, limit + truncated")
    func search() async throws {
        let outside = try TempDir.make(["zz/priloha-hidden.txt": .file("")])
        let t = try TempDir.make(["a/Příloha.txt": .file(""), "a/b/prilohy.md": .file(""), "c/x.bin": .file(""), "c/link": .symlink(outside.url.path)])
        let r = try await collect(FilenameSearch.search(root: t.url, query: "PRILOH"))
        #expect(Set(r.names) == ["Příloha.txt", "prilohy.md"] && !r.truncated)       // not "priloha-hidden.txt" behind the symlink
        let g = try await collect(FilenameSearch.search(root: t.url, query: "*.bin"))
        #expect(g.names == ["x.bin"])
        let lim = try await collect(FilenameSearch.search(root: t.url, query: "", limit: 3))
        #expect(lim.names.count == 3 && lim.truncated)
        let exact = try await collect(FilenameSearch.search(root: t.url, query: "x.bin", limit: 1))
        #expect(exact.names == ["x.bin"] && exact.truncated)                         // hitting the limit exactly counts as truncated
    }

    @Test("M2-AC-10 search honours cancellation: the walk stops (no further hits after the flag)")
    func cancel() async throws {
        var items: [String: Fixture] = [:]
        for i in 0..<3000 { items["d\(i)/f\(i).txt"] = .file("") }   // far more than the stream can buffer before the cancel lands
        let t = try TempDir.make(items)
        nonisolated(unsafe) var emitted = 0
        let stopAfter = 5
        let truncated = FilenameSearch.walk(root: t.url, query: "f", showHidden: false, limit: 1_000,
                                            shouldStop: { emitted >= stopAfter }, emit: { _ in emitted += 1 })
        #expect(emitted <= stopAfter + 1 && !truncated)    // stops at the next directory boundary
        // and through the stream: a cancelled consumer ends the producer without hanging
        let task = Task { () -> Int in
            var n = 0
            do { for try await _ in FilenameSearch.search(root: t.url, query: "f") { n += 1; if n == 5 { withUnsafeCurrentTask { $0?.cancel() } } } } catch {}
            return n
        }
        let n = await task.value
        #expect(n < 3000)
    }

    @Test("M2-AC-22 folder size: recursive, symlinks not followed, hard links once, partial on unreadable, cached by mark")
    func sizes() async throws {
        let t = try TempDir.make(["f/a": .bytes(100), "f/s/b": .bytes(50), "f/link": .symlink("/etc"), "f/locked/c": .bytes(10)])
        try FileManager.default.createSymbolicLink(atPath: t.path("f/dup").path, withDestinationPath: "a")
        try FileManager.default.linkItem(at: t.path("f/a"), to: t.path("f/s/hard"))
        let sizer = FolderSizer()
        let s = try await sizer.size(of: t.path("f"))
        #expect(s.bytes == 160 && s.files == 3 && !s.partial)           // a (+hard link once), b, c
        let known = await sizer.known(t.path("f")); #expect(known == s)
        try "grow".write(to: t.path("f/new"), atomically: true, encoding: .utf8)   // changes the folder mark
        let afterChange = await sizer.known(t.path("f")); #expect(afterChange == nil)
        let s2 = try await sizer.size(of: t.path("f")); #expect(s2.bytes == 164)
    }

    @Test("M2-AC-22 unreadable subfolder gives partial", .enabled(if: geteuid() != 0))
    func partial() async throws {
        let t = try TempDir.make(["f/ok": .bytes(5), "f/no/x": .bytes(9)])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: t.path("f/no").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: t.path("f/no").path) }
        let s = try await FolderSizer().size(of: t.path("f"))
        #expect(s.partial && s.bytes == 5)
    }

    @Test("M2-AC-22 folder size throws on cancellation")
    func sizeCancel() async throws {
        var items: [String: Fixture] = [:]
        for i in 0..<200 { items["d\(i)/f"] = .bytes(1) }
        let t = try TempDir.make(items)
        let task = Task { try await FolderSizer().size(of: t.url) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

@Suite struct FolderSizeSortTests {
    @Test("M2-AC-23 size sort uses computed folder sizes when known")
    func sortByComputed() {
        func e(_ n: String, dir: Bool, size: Int64 = 0) -> Entry {
            Entry(url: URL(fileURLWithPath: "/p/\(n)"), name: n, kind: dir ? .directory : .file, size: dir ? nil : size, modified: tOld,
                  isHidden: false, isPackage: false, mark: FileMark(device: 1, inode: 1, size: size, modified: tOld))
        }
        let es = [e("a", dir: true), e("b", dir: true), e("c", dir: true)]
        let spec = SortSpec(key: .size)                                 // largest first
        #expect(sorted(es, by: spec).map(\.name) == ["a", "b", "c"])    // unknown sizes: name order
        #expect(sorted(es, by: spec, folderSizes: ["a": 5, "b": 50, "c": 20]).map(\.name) == ["b", "c", "a"])
        var p = PaneState(folder: URL(fileURLWithPath: "/"), sort: spec)
        var sync = ListingSync(sort: spec)
        p.load(es); p.folderSizes = ["a": 1, "c": 9]       // b unknown = 0
        let ticket = sync.sizesChanged(p)                   // the setter no longer sorts (V17-AC-16): the ticket does
        let t = ticket!
        var l = sync.land(sync.input(p).prepare(p.unfilteredEntries), t, into: &p)
        if case .reprepare(let i) = l { l = sync.land(i.prepare(p.unfilteredEntries), t, into: &p) }
        #expect(p.visible.map(\.name) == ["c", "a", "b"])
    }
}
