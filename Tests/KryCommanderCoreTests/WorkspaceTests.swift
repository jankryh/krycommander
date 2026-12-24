import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct WorkspaceTests {
    static func u(_ p: String) -> URL { URL(fileURLWithPath: p) }

    @Test("M2-AC-01 visit pushes and clears forward; back/forward nil at ends; capacity 100")
    func history() {
        var h = NavigationHistory(start: Self.u("/a"))
        var r = [h.back(), h.forward()]
        #expect(r[0] == nil && r[1] == nil)
        h.visit(Self.u("/b")); h.visit(Self.u("/c"))
        r = [h.back(), h.back(), h.back()]
        #expect(r == [Self.u("/b"), Self.u("/a"), nil])
        let f = h.forward()
        #expect(f == Self.u("/b"))
        h.visit(Self.u("/d"))                                   // clears forward (/c)
        let f2 = h.forward()
        #expect(f2 == nil && h.current == Self.u("/d"))
        for i in 0..<150 { h.visit(Self.u("/x\(i)")) }
        #expect(h.entries.count == 100 && h.current == Self.u("/x149") && h.entries.first == Self.u("/x50"))
    }

    @Test("M2-AC-02 tabs: open at current folder, last tab cannot close, cycling wraps, own history")
    func tabs() {
        var t = PaneTabs(folder: Self.u("/a"))
        let c0 = t.close(); #expect(!c0)
        t.current.history.visit(Self.u("/b"))
        t.open()
        #expect(t.tabs.count == 2 && t.current.folder == Self.u("/b") && t.current.history.entries == [Self.u("/b")])
        t.cycle(1); #expect(t.active == 0 && t.current.history.entries.count == 2)
        t.cycle(-1); #expect(t.active == 1)
        let c1 = t.close(); #expect(c1 && t.tabs.count == 1 && t.active == 0)
    }

    @Test("M2-AC-03 WorkspaceState round-trips; missing folder falls back to nearest ancestor, then home")
    func roundTrip() throws {
        let tmp = try TempDir.make(["a/b/c": .folder])
        let home = tmp.path("home")
        var s = WorkspaceState(home: home, volumes: [])
        #expect(s.mode == .dark && s.zoom.percent == 100 && s.renameInline && s.accent == .orange)   // defaults
        s.left.current.history.visit(tmp.path("a/b/c"))
        s.right.current.history.visit(Self.u("/nonexistent-krc/x/y"))
        s.places.add(tmp.path("a")); s.zoom = ZoomLevel(percent: 130); s.mode = .dark; s.accent = .green
        let data = try s.encoded()
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: data) == s)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: tmp.path("a/b/c"))
        let r = try WorkspaceState.restore(from: data, home: home)
        #expect(r.left.current.folder == tmp.path("a/b").standardizedFileURL)
        #expect(r.right.current.folder == Self.u("/"))          // "/" is the nearest existing ancestor
        #expect(r.zoom.percent == 130 && r.mode == .dark && r.accent == .green && r.places.items.count == 6)
        let r2 = try WorkspaceState.restore(from: data, home: home, exists: { $0 == home })
        #expect(r2.left.current.folder == home && r2.right.current.folder == home)
    }

    @Test("M2-AC-05 places: dedupe by standardized path, rename, remove, reorder, default name")
    func places() {
        var p = Places()
        let a1 = p.add(Self.u("/x/y")), a2 = p.add(Self.u("/x/z/../y")); #expect(a1 && !a2)
        p.add(Self.u("/q")); p.add(Self.u("/r"))
        #expect(p.items.map(\.name) == ["y", "q", "r"])
        p.rename("/q", to: "Quick"); p.move(from: 2, to: 0)
        #expect(p.items.map(\.name) == ["r", "y", "Quick"])
        p.remove("/x/y"); #expect(p.items.count == 2)
    }

    @Test("M2-AC-07 recent: 50 per list, dedupe, newest first, missing flagged not dropped")
    func recent() {
        var r = RecentActivity()
        for i in 0..<60 { r.visitFolder(Self.u("/f\(i)")) }
        r.touchFile(Self.u("/a")); r.touchFile(Self.u("/b")); r.touchFile(Self.u("/a"))
        #expect(r.folders.count == 50 && r.folders.first == Self.u("/f59") && r.files == [Self.u("/a"), Self.u("/b")])
        let items = r.items(r.files, exists: { $0.path == "/a" })
        #expect(items.map(\.missing) == [false, true])
    }

    @Test("M2-AC-07 recent folders dedupe by resolved path (link and target are one entry)")
    func recentResolved() throws {
        let dir = try TempDir()
        try dir.add("real", .folder)
        try FileManager().createSymbolicLink(at: dir.url.appendingPathComponent("link"), withDestinationURL: dir.url.appendingPathComponent("real"))
        var r = RecentActivity()
        r.visitFolder(dir.url.appendingPathComponent("link")); r.visitFolder(dir.url.appendingPathComponent("real"))
        #expect(r.folders.count == 1)
    }

    @Test("M2 design r3: rail is visible by default")
    func railDefault() { #expect(WorkspaceState(home: Self.u("/Users/jan")).railVisible) }

    @Test("M2-AC-05 places are seeded when never saved, an emptied saved list stays empty")
    func placesSeed() throws {
        let home = Self.u("/Users/jan"), vol = Self.u("/Volumes/USB")
        let s = WorkspaceState(home: home, volumes: [vol])
        #expect(s.places.items.map(\.name) == ["Home", "Desktop", "Documents", "Downloads", "Applications", "USB"])
        // saved before seeding existed (no placesSeeded key, empty list) -> seeded once
        var json = try JSONSerialization.jsonObject(with: WorkspaceState(home: home, volumes: []).encoded()) as! [String: Any]
        json["places"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Places())); json["placesSeeded"] = nil
        let legacy = try JSONSerialization.data(withJSONObject: json)
        let r = try WorkspaceState.restore(from: legacy, home: home, volumes: [vol], exists: { _ in true })
        #expect(r.places.items.count == 6)
        // saved by this version with every place removed -> stays empty
        var e = WorkspaceState(home: home, volumes: [vol])
        for p in e.places.items { e.places.remove(p.id) }
        let r2 = try WorkspaceState.restore(from: e.encoded(), home: home, volumes: [vol], exists: { _ in true })
        #expect(r2.places.items.isEmpty)
    }

    @Test("M2 tab labels: folder name, parent prefix only for duplicates")
    func tabLabels() {
        var t = PaneTabs(folder: Self.u("/Users/alice"))
        t.open(); t.current.history.visit(Self.u("/tmp/x"))
        #expect(t.labels == ["alice", "x"])
        t.open(); t.current.history.visit(Self.u("/other/x"))
        #expect(t.labels == ["alice", "tmp/x", "other/x"])
        // Same folder twice: plain name in both (a parent prefix would not tell them apart).
        var s = PaneTabs(folder: Self.u("/Users/alice/Downloads")); s.open()
        #expect(s.labels == ["Downloads", "Downloads"])
    }

    @Test("M2-AC-08 breadcrumbs, volume root, ~ expansion")
    func crumbs() {
        let c = Breadcrumbs.components(for: Self.u("/Users/jan/x"))
        #expect(c.map(\.name) == ["/", "Users", "jan", "x"] && c[1].url.path == "/Users")
        let v = Breadcrumbs.components(for: Self.u("/Volumes/Disk/x"))
        #expect(v.map(\.name) == ["Disk", "x"] && v[0].url.path == "/Volumes/Disk")
        let home = Self.u("/Users/jan")
        #expect(PathInput.expand("~/x", home: home).path == "/Users/jan/x" && PathInput.expand("~", home: home) == home)
        #expect(PathInput.expand("/tmp/../etc", home: home).path == "/etc")
    }

    @Test("M2-AC-09 go-to completion lists folders by prefix")
    func completion() throws {
        let tmp = try TempDir.make(["Alpha/x": .folder, "alps": .folder, "beta": .folder, "file": .file("")])
        let c = PathInput.completions(for: tmp.url.path + "/al", home: tmp.url)
        #expect(c.map { ($0 as NSString).lastPathComponent } == ["Alpha", "alps"])
        #expect(PathInput.completions(for: tmp.url.path + "/", home: tmp.url).count == 3)
    }

    struct Box: Codable { let z: ZoomLevel }
    @Test("M2-AC-24 zoom steps 80–200, clamps, default 100, round-trips")
    func zoom() throws {
        var z = ZoomLevel()
        #expect(z.percent == 100)
        for _ in 0..<20 { z = z.zoomedIn() }
        #expect(z.percent == 200)
        for _ in 0..<20 { z = z.zoomedOut() }
        #expect(z.percent == 80 && ZoomLevel(percent: 137).percent == 130)
        let d = try JSONEncoder().encode(Box(z: ZoomLevel(percent: 150)))
        #expect(try JSONDecoder().decode(Box.self, from: d).z.percent == 150)
    }
}
