import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct ListingTests {
    @Test("M1-AC-01 lister returns kinds, sizes, marks; hides dot entries; symlinks not followed")
    func lister() throws {
        let t = try TempDir.make(["a.txt": .file("hello", modified: tOld), "dir/x": .file("x"), ".hid": .file("h"),
                                  "link": .symlink("dir"), "App.app/": .folder])
        let l = DirectoryLister()
        let vis = try l.list(t.url, showHidden: false)
        #expect(Set(vis.map(\.name)) == ["a.txt", "dir", "link", "App.app"])
        let a = try #require(vis.first { $0.name == "a.txt" })
        #expect(a.kind == .file && a.size == 5 && a.modified == tOld)
        #expect(a.mark.size == 5 && a.mark.inode != 0 && a.mark.modified == tOld)
        #expect(vis.first { $0.name == "dir" }?.size == nil)
        #expect(vis.first { $0.name == "link" }?.kind == .symlink)
        #expect(vis.first { $0.name == "App.app" }?.isPackage == true)
        let all = try l.list(t.url, showHidden: true)
        #expect(all.count == vis.count + 1 && all.first { $0.name == ".hid" }?.isHidden == true)
    }

    @Test("M1-AC-33 opening a symlink to a folder enters it; links to files, broken links and packages do not")
    func symlinkFolderTarget() throws {
        let t = try TempDir.make(["dir/x": .file("x"), "f.txt": .file("f"), "App.app/": .folder,
                                  "toDir": .symlink("dir"), "toFile": .symlink("f.txt"), "broken": .symlink("nope")])
        let all = try DirectoryLister().list(t.url, showHidden: false)
        func target(_ n: String) -> URL? { DirectoryLister.folderTarget(of: all.first { $0.name == n }!) }
        #expect(target("toDir")?.lastPathComponent == "toDir")
        #expect(try DirectoryLister().list(target("toDir")!, showHidden: false).map(\.name) == ["x"])
        #expect(target("dir")?.lastPathComponent == "dir")
        #expect(target("toFile") == nil && target("broken") == nil && target("f.txt") == nil && target("App.app") == nil)
    }

    @Test("M1-AC-02 missing path throws notFound")
    func missing() throws {
        let t = try TempDir.make()
        let p = t.path("nope").path
        #expect(throws: CoreError.notFound(p)) { try DirectoryLister().list(t.path("nope"), showHidden: false) }
    }

    @Test("M1-AC-02 unreadable folder throws permissionDenied", .enabled(if: geteuid() != 0))
    func unreadable() throws {
        let t = try TempDir.make(["locked/f": .file("x")])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: t.path("locked").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: t.path("locked").path) }
        #expect(throws: CoreError.permissionDenied(t.path("locked").path)) {
            try DirectoryLister().list(t.path("locked"), showHidden: false)
        }
    }

    private func e(_ name: String, dir: Bool = false, size: Int64 = 0, date: Date = tOld) -> Entry {
        let m = FileMark(device: 1, inode: 1, size: size, modified: date)
        return Entry(url: URL(fileURLWithPath: "/x/\(name)"), name: name, kind: dir ? .directory : .file,
                     size: dir ? nil : size, modified: date, isHidden: false, isPackage: false, mark: m)
    }

    @Test("M1-AC-03 folders first, natural case/diacritic-insensitive name sort")
    func sortName() {
        let es = [e("file10"), e("file2"), e("Éa"), e("zdir", dir: true), e("eb"), e("EA")]
        #expect(sorted(es, by: SortSpec(key: .name)).map(\.name) == ["zdir", "EA", "Éa", "eb", "file2", "file10"])
        #expect(sorted(es, by: SortSpec(key: .name, ascending: false)).map(\.name).first == "zdir")
    }

    @Test("M1-AC-03 date newest first, size largest first, folders by name, toggle flips, ties by name")
    func sortDateSize() {
        let es = [e("a", size: 1, date: tOld), e("b", size: 9, date: tNew), e("c", size: 9, date: tMid),
                  e("d2", dir: true, date: tNew), e("d1", dir: true, date: tOld)]
        #expect(sorted(es, by: SortSpec(key: .date)).map(\.name) == ["d2", "d1", "b", "c", "a"])
        #expect(sorted(es, by: SortSpec(key: .size)).map(\.name) == ["d1", "d2", "b", "c", "a"])
        let s = SortSpec(key: .size)
        #expect(s.toggled(.size).ascending && !s.toggled(.size).toggled(.size).ascending)
        #expect(s.toggled(.name) == SortSpec(key: .name) && s.toggled(.date).ascending == false)
    }

    @Test("M1-AC-04 filter folding and glob", arguments: [
        ("cez", "ČEZ_faktura.pdf", true), ("zlutoucky", "Žluťoučký", true), ("", "anything", true),
        ("*.pdf", "a.PDF", true), ("*.pdf", "a.pdf.txt", false), ("a?c", "abc", true), ("a?c", "abbc", false),
        ("xyz", "abc", false), ("a*c*", "abXcY", true),
    ])
    func filter(q: String, name: String, ok: Bool) { #expect(FilterQuery(q).matches(name) == ok) }
}
