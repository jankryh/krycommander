import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct TabsV12Tests {
    func tabs(_ names: [String]) -> PaneTabs {
        var t = PaneTabs(folder: URL(fileURLWithPath: "/\(names[0])"))
        for n in names.dropFirst() { t.open(); t.current = TabState(folder: URL(fileURLWithPath: "/\(n)")) }
        return t
    }
    func order(_ t: PaneTabs) -> [String] { t.tabs.map { $0.folder.lastPathComponent } }

    @Test("V12-AC-12 close(at:) keeps the active tab, refuses the last, close() = close(at: active)")
    func close() {
        var t = tabs(["a", "b", "c", "d"]); t.select(2)             // active c
        let r1 = t.close(at: 0); #expect(r1); #expect(order(t) == ["b", "c", "d"] && t.current.folder.lastPathComponent == "c")
        let r2 = t.close(at: 2); #expect(r2); #expect(t.current.folder.lastPathComponent == "c")
        let r3 = t.close(at: 1); #expect(r3); #expect(order(t) == ["b"] && t.active == 0)   // active closed -> neighbour
        let r4 = t.close(at: 0), r5 = t.close(), r6 = t.close(at: 5); #expect(!r4 && !r5 && !r6 && t.tabs.count == 1)
        var u = tabs(["a", "b", "c"]); u.select(1); let r7 = u.close(); #expect(r7); #expect(order(u) == ["a", "c"] && u.active == 1)
    }

    @Test("V12-AC-13 closeOthers leaves one active tab; duplicate copies state and activates the copy")
    func othersDuplicate() {
        var t = tabs(["a", "b", "c", "d"])
        t.closeOthers(keeping: 0)
        #expect(order(t) == ["a"] && t.active == 0)
        let q1 = t.reopenClosed(); #expect(q1 && order(t) == ["a", "b"] && t.active == 1)           // closest (b) reopens first
        let q2 = t.reopenClosed(), q3 = t.reopenClosed(), q4 = t.reopenClosed(); #expect(q2 && q3 && !q4)
        var d = tabs(["a", "b"]); d.select(0)
        d.current.sort = SortSpec(key: .size); d.current.filter = "x"; d.current.history.visit(URL(fileURLWithPath: "/z"))
        d.duplicate(at: 0)
        #expect(order(d) == ["z", "z", "b"] && d.active == 1)
        #expect(d.tabs[1] == d.tabs[0] && d.tabs[1].sort.key == .size && d.tabs[1].filter == "x")
    }

    @Test("V12-AC-14 reopenClosed: LIFO, original index (clamped), at most 10, not encoded, 1.1 JSON decodes")
    func reopen() throws {
        var t = tabs(["a", "b", "c"])
        let e0 = t.reopenClosed(); #expect(!e0)
        t.close(at: 0); t.close(at: 1)                              // closes a (idx 0), then c (idx 1)
        #expect(order(t) == ["b"])
        let p1 = t.reopenClosed(); #expect(p1 && order(t) == ["b", "c"] && t.active == 1)
        let p2 = t.reopenClosed(); #expect(p2 && order(t) == ["a", "b", "c"] && t.active == 0)
        var many = tabs((0..<13).map { "t\($0)" })
        for _ in 0..<12 { many.close(at: 0) }                       // closes t0…t11; only the last 10 survive
        var back: [String] = []
        while many.reopenClosed() { back.append(many.tabs[0].folder.lastPathComponent) }
        #expect(back.count == 10 && back.first == "t11" && back.last == "t2")
        var c = tabs(["a", "b"]); c.close(at: 1)
        let json = String(data: try JSONEncoder().encode(c), encoding: .utf8)!
        #expect(!json.contains("closed"))
        let rt = try JSONDecoder().decode(PaneTabs.self, from: JSONEncoder().encode(c))
        #expect(!rt.canReopen && rt.tabs == c.tabs)
    }

    @Test("V12-AC-16 reopenTab is a unique command with the slash name reopen")
    func command() {
        #expect(CommandRegistry.byID("reopenTab")?.slash == "reopen" && CommandRegistry.bySlash("reopen")?.shortcut == "⇧⌘T")
        #expect(Set(CommandRegistry.all.map(\.id)).count == CommandRegistry.all.count)
    }
}

@Suite struct RailV12Tests {
    @Test("V12-AC-03 clampWidth: 140…400, NaN/negative → 180")
    func clamp() {
        #expect(RailLayout.clampWidth(100) == 140 && RailLayout.clampWidth(500) == 400 && RailLayout.clampWidth(250) == 250)
        #expect(RailLayout.clampWidth(.nan) == 180 && RailLayout.clampWidth(-5) == 180 && RailLayout.clampWidth(.infinity) == 180)
        #expect(RailLayout.clampWidth(140) == 140 && RailLayout.clampWidth(400) == 400)
    }

    @Test("V12-AC-02 railWidth and railCollapsed round-trip; a 1.1 file decodes with the defaults")
    func persist() throws {
        let home = URL(fileURLWithPath: "/h")
        var s = WorkspaceState(home: home, volumes: [])
        #expect(s.railWidth == 180 && s.railCollapsed.isEmpty)
        s.railWidth = 260; s.railCollapsed = [.recentFiles, .places]
        let back = try JSONDecoder().decode(WorkspaceState.self, from: s.encoded())
        #expect(back.railWidth == 260 && back.railCollapsed == [.recentFiles, .places] && back == s)
        // a file saved by 1.1: no such keys
        var obj = try JSONSerialization.jsonObject(with: s.encoded()) as! [String: Any]
        obj["railWidth"] = nil; obj["railCollapsed"] = nil
        let old = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.railWidth == 180 && old.railCollapsed.isEmpty)
        obj["railWidth"] = 9999.0
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).railWidth == 400)
    }
}
