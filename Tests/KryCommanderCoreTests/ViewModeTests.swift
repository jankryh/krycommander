import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct ViewModeTests {
    static let home = URL(fileURLWithPath: "/h")

    @Test("V13-AC-63 view mode round-trips, a 1.2 tab without the key is full, duplicate copies it, open() inherits it")
    func persistence() throws {
        var s = WorkspaceState(home: Self.home)
        s.left.current.viewMode = .tree
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: s.encoded()).left.current.viewMode == .tree)
        var obj = try #require(JSONSerialization.jsonObject(with: s.encoded()) as? [String: Any])
        var left = obj["left"] as! [String: Any]; var tabs = left["tabs"] as! [[String: Any]]
        tabs[0].removeValue(forKey: "viewMode"); left["tabs"] = tabs; obj["left"] = left
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).left.current.viewMode == .full)
        tabs[0]["viewMode"] = "carousel"; left["tabs"] = tabs; obj["left"] = left       // unknown value: still opens
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).left.current.viewMode == .full)
        var p = PaneTabs(folder: Self.home)
        p.current.viewMode = .thumbnails
        p.duplicate(at: 0); #expect(p.current.viewMode == .thumbnails)
        p.current.viewMode = .brief
        p.open(); #expect(p.current.viewMode == .brief && p.tabs.count == 3)
    }

    @Test("V13-AC-64 brief layout: rows from height, columns from count, width fills but not below the minimum; index and position are inverse")
    func brief() {
        let l = BriefLayout.layout(count: 25, paneWidth: 900, paneHeight: 100, rowHeight: 20, minColumnWidth: 100)
        #expect(l.rowsPerColumn == 5 && l.columns == 5 && l.columnWidth == 180)
        let narrow = BriefLayout.layout(count: 25, paneWidth: 300, paneHeight: 100, rowHeight: 20, minColumnWidth: 100)
        #expect(narrow.columnWidth == 100)
        let tiny = BriefLayout.layout(count: 3, paneWidth: 300, paneHeight: 5, rowHeight: 20, minColumnWidth: 100)
        #expect(tiny.rowsPerColumn == 1 && tiny.columns == 3)
        #expect(BriefLayout.layout(count: 0, paneWidth: 300, paneHeight: 100, rowHeight: 20, minColumnWidth: 100).columns == 0)
        for i in 0..<l.count {
            let p = try! #require(l.position(of: i))
            #expect(l.index(column: p.column, row: p.row) == i)
        }
        #expect(l.position(of: 25) == nil && l.index(column: 4, row: 4) == 24 && l.index(column: 5, row: 0) == nil)
        let odd = BriefLayout.layout(count: 7, paneWidth: 300, paneHeight: 60, rowHeight: 20, minColumnWidth: 10)
        #expect(odd.columns == 3 && odd.index(column: 2, row: 1) == nil && odd.index(column: 2, row: 0) == 6)
        // Left / Right by a column = pageUp/pageDown(rowsPerColumn) on the shared PaneState
        var st = PaneState(folder: Self.home); st.load((0..<7).map { Self.entry("f\($0)") })
        st.focus("f4"); st.move(.pageUp(odd.rowsPerColumn)); #expect(st.cursorEntry?.name == "f1")
        st.move(.pageDown(odd.rowsPerColumn)); #expect(st.cursorEntry?.name == "f4")
    }

    @Test("V13-AC-65 grid columns = max(1, floor(width / (cell + spacing))); visible range has one row of margin and is clamped")
    func grid() {
        let g = GridLayout(width: 500, cell: 100, spacing: 10, count: 100)
        #expect(g.columns == 4 && GridLayout(width: 5, cell: 100, spacing: 10, count: 3).columns == 1)
        #expect(g.visibleRange(offset: 0, viewportHeight: 220) == 0..<12)              // rows 0…1 + 1 margin row
        #expect(g.visibleRange(offset: 1100, viewportHeight: 220) == 36..<52)          // rows 10…11, margin 9 and 12 → rows 9…12
        #expect(g.visibleRange(offset: 1e9, viewportHeight: 220).upperBound == 100)
        #expect(GridLayout(width: 500, cell: 100, spacing: 10, count: 6).visibleRange(offset: 0, viewportHeight: 5000) == 0..<6)
        #expect(GridLayout(width: 500, cell: 100, spacing: 10, count: 0).visibleRange(offset: 0, viewportHeight: 100).isEmpty)
    }

    @Test("V13-AC-66 size clamps to 64…256 in steps of 32, default 128, stored in the workspace; policy skips evicted, network, folders")
    func thumbnails() throws {
        #expect(ThumbnailSize.clamp(10) == 64 && ThumbnailSize.clamp(1000) == 256 && ThumbnailSize.clamp(130) == 128)
        #expect(ThumbnailSize.clamp(145) == 160 && ThumbnailSize.clamp(Double.nan) == 128 && ThumbnailSize.default == 128)
        var s = WorkspaceState(home: Self.home)
        #expect(s.thumbnailSize == 128)
        s.thumbnailSize = 192
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: s.encoded()).thumbnailSize == 192)
        var obj = try #require(JSONSerialization.jsonObject(with: s.encoded()) as? [String: Any])
        obj.removeValue(forKey: "thumbnailSize")
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).thumbnailSize == 128)
        obj["thumbnailSize"] = 999
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).thumbnailSize == 256)

        typealias C = ThumbnailCandidate   // V14-AC-54: the cloud state replaces isUbiquitous/isDownloaded/cached
        #expect(ThumbnailPolicy.shouldRequest(C()))
        for s in CloudState.allCases { #expect(ThumbnailPolicy.shouldRequest(C(cloud: s)) == s.mayRead) }
        #expect(!ThumbnailPolicy.shouldRequest(C(cloud: .notDownloaded)) && !ThumbnailPolicy.shouldRequest(C(cloud: .downloading)))
        #expect(!ThumbnailPolicy.shouldRequest(C(onNetworkVolume: true)))
        #expect(!ThumbnailPolicy.shouldRequest(C(isFolder: true)) && !ThumbnailPolicy.shouldRequest(C(isPackage: true)))

        // request bookkeeping: only visible, eligible cells start; scrolled-away cells are cancelled; delivered ones are not restarted
        var r = ThumbnailRequests()
        var a = r.update(visible: 0..<4, eligible: { $0 != 1 })
        #expect(a.start == [0, 2, 3] && a.cancel.isEmpty)
        r.finish(0)
        a = r.update(visible: 2..<6, eligible: { _ in true }, have: { $0 == 0 })
        #expect(a.start == [4, 5] && a.cancel.isEmpty && r.inFlight == [2, 3, 4, 5])
        a = r.update(visible: 4..<6, eligible: { _ in true })
        #expect(a.start.isEmpty && a.cancel == [2, 3] && r.inFlight == [4, 5])
        #expect(r.cancelAll() == [4, 5] && r.inFlight.isEmpty)
    }

    static func entry(_ n: String, dir: Bool = false) -> Entry {
        Entry(url: home.appendingPathComponent(n), name: n, kind: dir ? .directory : .file, size: dir ? nil : 1,
              modified: Date(timeIntervalSince1970: 1), isHidden: n.hasPrefix("."), isPackage: false, mark: .none)
    }

    @Test("V13-AC-72 part D: view commands are registered with unique ids, slashes and shortcuts and localized")
    func commands() throws {
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for (id, slash, key) in [("viewBrief", "brief", "⌥⌘1"), ("viewFull", "full", "⌥⌘2"), ("viewTree", "tree", "⌥⌘3"), ("viewThumbnails", "thumbs", "⌥⌘4")] {
            let c = try #require(CommandRegistry.byID(id))
            #expect(c.slash == slash && c.shortcut == key && CommandRegistry.bySlash(slash)?.id == id && en.contains(c.titleKey) && cs.contains(c.titleKey))
        }
        let all = CommandRegistry.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count && Set(en) == Set(cs))
    }

    @Test("V13-AC-69 core part: marks, cursor and filter are PaneState for every mode; a mode switch changes only the tab's mode")
    func sharedModel() {
        var p = PaneTabs(folder: Self.home)
        var st = PaneState(folder: Self.home); st.load(["a", "b", "c"].map { Self.entry($0) })
        st.focus("b"); st.toggleMark(advance: false); st.filter = "b"
        let before = (st.selection, st.cursorEntry?.name, st.filter)
        for m in ViewMode.allCases { p.current.viewMode = m }
        #expect(st.selection == before.0 && st.cursorEntry?.name == before.1 && st.filter == before.2)
    }
}

@Suite struct TreeStateTests {
    typealias E = ViewModeTests
    static let root = URL(fileURLWithPath: "/r")
    /// path → children; nil = unreadable
    static func provider(_ t: [String: [String]]) -> TreeState.Children {
        { u in
            guard let k = t[u.path] else { return nil }
            return k.map { E.entry($0, dir: true).with(url: u.appendingPathComponent($0)) }
        }
    }
    static let tree = ["/r": ["b", "a", ".hid"], "/r/a": ["a2", "a1"], "/r/a/a1": ["deep"], "/r/b": []]

    @Test("V13-AC-67 rows flatten depth-first sorted by name; hidden folders follow the setting; right expands or enters; left collapses or goes to the parent")
    func navigation() {
        var t = TreeState(root: Self.root, children: Self.provider(Self.tree))
        #expect(t.rows.map(\.name) == ["a", "b"])
        t.right(); #expect(t.rows.map(\.name) == ["a", "a1", "a2", "b"] && t.cursorRow?.name == "a")
        t.right(); #expect(t.cursorRow?.name == "a1")
        t.right(); #expect(t.rows.map(\.name) == ["a", "a1", "deep", "a2", "b"])
        t.move(.down); #expect(t.cursorRow?.name == "deep")
        t.left(); #expect(t.cursorRow?.name == "a1")               // not expanded -> parent
        t.left(); #expect(t.rows.map(\.name) == ["a", "a1", "a2", "b"] && t.cursorRow?.name == "a1")   // collapse a1
        t.left(); #expect(t.cursorRow?.name == "a")
        t.left(); #expect(t.rows.map(\.name) == ["a", "b"])        // collapse a
        t.left(); #expect(t.cursorRow?.name == "a")                // top level: stays
        t.showHidden = true; #expect(t.rows.map(\.name) == [".hid", "a", "b"])
        #expect(t.enterTarget == t.cursorRow?.url)
    }

    @Test("V13-AC-67 an unreadable folder expands to nothing; children load lazily (only when expanded)")
    func unreadableAndLazy() {
        final class Calls: @unchecked Sendable { var paths: [String] = []; let l = NSLock(); func add(_ p: String) { l.withLock { paths.append(p) } } }
        let calls = Calls(), base = Self.provider(["/r": ["x", "y"], "/r/x": ["x1"]])
        var t = TreeState(root: Self.root) { calls.add($0.path); return base($0) }
        #expect(calls.paths == ["/r"])
        t.move(.down); t.right()                                    // y: unreadable
        #expect(t.rows.map(\.name) == ["x", "y"] && t.cursorRow?.name == "y")
        #expect(!calls.paths.contains("/r/x"))
        t.move(.up); t.right(); #expect(t.rows.map(\.name) == ["x", "x1", "y"] && calls.paths.contains("/r/x"))
    }

    @Test("V13-AC-67 a filter keeps matches and their ancestors; marks are paths on any level and targets returns them, else the cursor folder")
    func filterAndMarks() {
        var t = TreeState(root: Self.root, children: Self.provider(Self.tree))
        t.right(); t.right(); t.right()
        t.filter = "deep"
        #expect(t.rows.map(\.name) == ["a", "a1", "deep"])
        t.filter = ""
        #expect(t.targets.map(\.path) == ["/r/a/a1"])               // cursor folder (a1) while nothing is marked
        t.toggleMark(row: 0); t.toggleMark(row: 2)                  // a and deep (different levels)
        t.move(.end)
        #expect(t.targets.map(\.path) == ["/r/a", "/r/a/a1/deep"])
        t.toggleMark(row: 0); #expect(t.targets.map(\.path) == ["/r/a/a1/deep"])
        t.reroot(URL(fileURLWithPath: "/r/a")); #expect(t.rows.map(\.name) == ["a1", "a2"] && t.marks.isEmpty)
    }

    @Test("V13-AC-67 a mark in a collapsed branch survives refresh(): targetEntries covers every target; contextTargets: marked row -> all marked, unmarked row -> that row, marks unchanged")
    func marksSurviveRefresh() {
        var t = TreeState(root: Self.root, children: Self.provider(Self.tree))
        t.right(); t.move(.down); t.toggleMark()                    // a expanded, a1 marked
        t.move(.end); t.toggleMark()                                // b marked
        t.move(.home); t.left()                                     // collapse a
        t.refresh()
        #expect(t.targets.map(\.path) == ["/r/a/a1", "/r/b"])
        #expect(t.targetEntries.map(\.url.path) == t.targets.map(\.path))
        #expect(t.contextTargets(row: 1).map(\.url.path) == ["/r/a/a1", "/r/b"])      // b is marked -> all marked
        #expect(t.contextTargets(row: 0).map(\.url.path) == ["/r/a"])                 // a is not -> only a
        #expect(t.marks == ["/r/a/a1", "/r/b"])
    }

    @Test("V13-AC-58 owner-listed tree: nothing listed until needed, deliveries fill children, a stale delivery is ignored")
    func supplied() {
        var t = TreeState(root: Self.root)
        #expect(t.rows.isEmpty && t.missing.map(\.path) == ["/r"])
        let p = Self.provider(Self.tree)
        t.supply(Self.root, p(Self.root))
        #expect(t.rows.map(\.name) == ["a", "b"] && t.missing.isEmpty)       // /r/a not asked for: collapsed
        t.right(); #expect(t.missing.map(\.path) == ["/r/a"] && t.rows.map(\.name) == ["a", "b"])
        t.supply(URL(fileURLWithPath: "/r/b"), []); #expect(t.rows.map(\.name) == ["a", "b"])   // never asked for
        t.supply(URL(fileURLWithPath: "/r/a"), p(URL(fileURLWithPath: "/r/a")))
        #expect(t.rows.map(\.name) == ["a", "a1", "a2", "b"])
        t.refresh()                                                  // old rows stay while the new listing is awaited
        #expect(t.rows.map(\.name) == ["a", "a1", "a2", "b"] && t.missing.map(\.path) == ["/r", "/r/a"])
        t.left(); t.supply(Self.root, p(Self.root))                  // a collapsed meanwhile
        t.supply(URL(fileURLWithPath: "/r/a"), []); #expect(t.rows.map(\.name) == ["a", "b"])
        t.right(); #expect(t.missing.map(\.path) == ["/r/a"])        // the ignored delivery left no trace: a is still unlisted
        t.reroot(URL(fileURLWithPath: "/r/a"))
        t.supply(URL(fileURLWithPath: "/r"), p(Self.root)); #expect(t.rows.isEmpty && t.missing.map(\.path) == ["/r/a"])   // late answer for the old root
    }

    @Test("V13-AC-67 a 2000-level deep tree flattens iteratively on a 512 KiB stack")
    func deep() async {
        let n = 2000
        let provider: TreeState.Children = { u in
            let d = u.pathComponents.count
            return d > n ? [] : [E.entry("d").with(url: u.appendingPathComponent("d"), dir: true)]
        }
        let depth: Int = await withCheckedContinuation { c in
            let th = Thread {
                var t = TreeState(root: URL(fileURLWithPath: "/"), children: provider)
                for _ in 0..<n { t.right(); t.move(.down) }
                c.resume(returning: t.rows.count)
            }
            th.stackSize = 512 * 1024; th.start()
        }
        #expect(depth >= n)
    }
}

extension Entry {
    func with(url: URL, dir: Bool = true) -> Entry {
        Entry(url: url, name: name, kind: dir ? .directory : kind, size: nil, modified: modified, isHidden: isHidden, isPackage: false, mark: mark)
    }
}
