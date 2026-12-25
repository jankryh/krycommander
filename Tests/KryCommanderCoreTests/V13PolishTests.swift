import Testing
import Foundation
@testable import KryCommanderCore

/// UI polish helpers that live in Core: Apply summary, counter sanitizing, tree root row and count, volume classification.
@Suite struct V13PolishTests {
    @Test("Apply summary counts the rows the plan applies: visible only, per direction, folders by subtree")
    func summary() async throws {
        let t = try TempDir.make(["L/lonly": .file("12345"), "L/dir/a": .file("a"), "L/dir/b": .file("bb"), "R/ronly": .file("zz"),
                                  "L/eq": .file("1", modified: Date(timeIntervalSince1970: 1000)), "R/eq": .file("1", modified: Date(timeIntervalSince1970: 1000))])
        var r = try await FolderCompare.compare(left: t.path("L"), right: t.path("R"), options: CompareOptions(), isPlaceholder: { _ in false })
        let s = SyncPlanner.summary(r)
        #expect(s.toRight == .init(rows: 2, files: 3, folders: 1, bytes: 8) && s.toLeft == .init(rows: 1, files: 1, bytes: 2) && s.trash.rows == 0)
        #expect(s.changes == 3)
        r.show = [.leftOnly]                                           // hidden rows are not applied, so not counted
        #expect(SyncPlanner.summary(r).changes == 2 && SyncPlanner.summary(r).toLeft.rows == 0)
        r.show = .changes; r.setMode(.mirrorLeftToRight)
        let m = SyncPlanner.summary(r)
        #expect(m.trash == .init(rows: 1, files: 1, bytes: 2) && m.toLeft.rows == 0 && m.changes == 3)
        #expect(try SyncPlanner.plans(r).count == 2)                   // same rows as the plans: copy + trash
    }

    @Test("a folder facing a file keeps real totals, never a 0-file folder")
    func clashTotals() async throws {
        let t = try TempDir.make(["L/c": .file("f"), "R/c/x": .file("12"), "R/c/y": .file("3")])
        let r = try await FolderCompare.compare(left: t.path("L"), right: t.path("R"), options: CompareOptions(), isPlaceholder: { _ in false })
        #expect(r.rows[0].status == .typeConflict && r.rows[0].right?.items == 2 && r.rows[0].right?.size == 3)
    }

    @Test("counter fields: digits stay in 1...20, a step of 0 becomes 1; valid values are untouched")
    func counterFields() {
        var s = MultiRenameSpec(); s.counterDigits = 0; s.counterStep = 0
        let a = MultiRename.sanitized(s)
        #expect(a.counterDigits == 1 && a.counterStep == 1)
        s.counterDigits = 99; s.counterStep = -2; s.counterStart = -5
        let b = MultiRename.sanitized(s)
        #expect(b.counterDigits == 20 && b.counterStep == -2 && b.counterStart == -5)
    }

    static func entry(_ n: String) -> Entry {
        Entry(url: URL(fileURLWithPath: "/r/\(n)"), name: n, kind: .directory, size: nil, modified: Date(timeIntervalSince1970: 0), isHidden: n.hasPrefix("."), isPackage: false, mark: .none)
    }
    static let kids: TreeState.Children = { u in u.path == "/r" ? ["b", "a", ".h"].map(entry) : [] }

    @Test("tree root row: depth 0, always open, children one level deeper; count excludes the root and hidden folders; left on the root keeps it open")
    func treeRoot() {
        var t = TreeState(root: URL(fileURLWithPath: "/r"), showRoot: true, children: Self.kids)
        #expect(t.rows.map(\.name) == ["r", "a", "b"] && t.rows.map(\.depth) == [0, 1, 1] && t.rows[0].expanded)
        #expect(t.visibleCount == 2)
        t.left(); #expect(t.rows.count == 3 && t.rows[0].expanded)
        t.showHidden = true; #expect(t.visibleCount == 3)
        t.filter = "a"; #expect(t.rows.map(\.name) == ["r", "a"] && t.visibleCount == 1)
        let plain = TreeState(root: URL(fileURLWithPath: "/r"), children: Self.kids)
        #expect(plain.visibleCount == 2 && plain.rows.map(\.depth) == [0, 0])
    }

    @Test("a mounted share is listed under Network only: DISKY and MÍSTA drop it; the volume of a folder is the longest mount prefix")
    func volumeClasses() {
        let nas = VolumeFacts(name: "nas", url: URL(fileURLWithPath: "/Volumes/nas"), isNetwork: true)
        let usb = VolumeFacts(name: "usb", url: URL(fileURLWithPath: "/Volumes/usb"), isInternal: false, isEjectable: true)
        let boot = VolumeFacts(name: "HD", url: URL(fileURLWithPath: "/"), isBoot: true)
        #expect(VolumeList.disks([nas, usb, boot]).map(\.name) == ["usb", "HD"])
        var p = Places(); p.add(URL(fileURLWithPath: "/Volumes/nas")); p.add(URL(fileURLWithPath: "/Volumes/usb")); p.add(URL(fileURLWithPath: "/Volumes/nasty"))
        #expect(VolumeList.places(p.items, hidingNetworkIn: [nas, usb, boot]).map(\.name) == ["usb", "nasty"])
        #expect(VolumeList.containing(URL(fileURLWithPath: "/Volumes/nas/a/b"), in: [boot, nas, usb])?.name == "nas")
        #expect(VolumeList.containing(URL(fileURLWithPath: "/Volumes/nasty/a"), in: [boot, nas, usb])?.name == "HD")
        #expect(VolumeList.containing(URL(fileURLWithPath: "/Users/x"), in: [nas, usb]) == nil)
    }
}

@Suite struct PluralFormTests {
    @Test("Czech 1 / 2-4 / 5+ and 0, English one/other")
    func forms() {
        let cs = [0, 1, 2, 4, 5, 11, 22].map { PluralForm.of($0, czech: true) }
        #expect(cs == [.many, .one, .few, .few, .many, .many, .many])
        #expect([0, 1, 2, 4].map { PluralForm.of($0, czech: false) } == [.many, .one, .many, .many])
    }
}

@Suite struct FavoritesTests {
    static let home = URL(fileURLWithPath: "/Users/jan")
    static func u(_ p: String) -> URL { URL(fileURLWithPath: p, isDirectory: true) }

    @Test("add at a position, duplicate refused, move, remove, clamped index")
    func edit() {
        var p = Places.defaults(home: Self.home)
        #expect(p.add(Self.u("/tmp/x"), at: 1) && p.items[1].name == "x")
        #expect(!p.add(Self.u("/tmp/x/../x"), at: 0) && p.items.count == 6)       // same standardized path
        #expect(p.add(Self.u("/tmp/y"), at: 99) && p.items.last?.name == "y")
        p.move(from: 6, to: 0); #expect(p.items.first?.name == "y")
        p.remove(p.items[0].id); #expect(p.items.count == 6 && p.items[0].name == "Home")
        let a = p.items[1].id, b = p.items[3].id
        p.move(a, before: b); #expect(p.items.map(\.name).prefix(4) == ["Home", "Desktop", "x", "Documents"])
        p.move(a, before: nil); #expect(p.items.last?.id == a)
        p.move("/nope", before: nil); #expect(p.items.count == 6)
    }

    @Test("a file adds its parent folder")
    func fileParent() {
        #expect(Places.folder(for: Self.u("/a/b/f.txt"), isDirectory: { _ in false }).path == "/a/b")
        #expect(Places.folder(for: Self.u("/a/b"), isDirectory: { _ in true }).path == "/a/b")
    }

    @Test("migration drops untouched volume entries once and keeps a renamed one and non-volume entries")
    func migration() throws {
        var s = WorkspaceState(home: Self.home)
        s.places.add(Self.u("/Volumes/USB")); s.places.add(Self.u("/Volumes/NAS"), name: "My NAS"); s.places.add(Self.u("/tmp/Volumes"))
        s.places.add(Self.u("/Volumes/USB/sub")); s.places.add(Self.u("/Volumesfoo"))
        var json = try JSONSerialization.jsonObject(with: s.encoded()) as! [String: Any]
        json["favoritesMigrated"] = nil
        let old = try JSONSerialization.data(withJSONObject: json)
        let r = try WorkspaceState.restore(from: old, home: Self.home, exists: { _ in true })
        #expect(r.places.items.map(\.name) == ["Home", "Desktop", "Documents", "Downloads", "Applications", "My NAS", "Volumes", "sub", "Volumesfoo"])
        // flag recorded: a volume added later is not touched by the next restore
        var again = r; again.places.add(Self.u("/Volumes/Later"))
        let r2 = try WorkspaceState.restore(from: again.encoded(), home: Self.home, exists: { _ in true })
        #expect(r2.places.items.contains { $0.name == "Later" })
    }

    @Test("a malformed favoritesMigrated does not reset the workspace")
    func badFlag() throws {
        var json = try JSONSerialization.jsonObject(with: WorkspaceState(home: Self.home).encoded()) as! [String: Any]
        json["favoritesMigrated"] = "yes"
        let r = try WorkspaceState.restore(from: JSONSerialization.data(withJSONObject: json), home: Self.home, exists: { _ in true })
        #expect(r.places.items.count == 5)
    }

    @Test("/place stays an alias of /fav")
    func alias() { #expect(CommandRegistry.bySlash("place")?.id == "addPlace" && CommandRegistry.bySlash("fav")?.id == "addPlace") }
}
