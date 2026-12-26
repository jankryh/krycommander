import Testing
import Foundation
@testable import KryCommanderCore

/// The 1.5 sort, kept as the reference the new order must equal element by element.
private func oldNatural(_ a: String, _ b: String) -> ComparisonResult { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric]) }
private func oldSorted(_ entries: [Entry], by spec: SortSpec) -> [Entry] {
    entries.sorted { a, b in
        let ad = a.kind == .directory, bd = b.kind == .directory
        if ad != bd { return ad }
        func byName() -> Bool? { let r = oldNatural(a.name, b.name); return r == .orderedSame ? nil : r == .orderedAscending }
        switch spec.key {
        case .name: if let n = byName() { return spec.ascending ? n : !n }
        case .date: if a.modified != b.modified { return (a.modified < b.modified) == spec.ascending }
        case .size:
            let sa = a.size ?? 0, sb = b.size ?? 0
            if sa != sb { return (sa < sb) == spec.ascending }
        case .ext:
            let r = oldNatural(Display.fileExtension(a), Display.fileExtension(b))
            if r != .orderedSame { return (r == .orderedAscending) == spec.ascending }
        case .created:
            switch (a.created, b.created) {
            case let (x?, y?): if x != y { return (x < y) == spec.ascending }
            case (nil, _?): return false
            case (_?, nil): return true
            case (nil, nil): break
            }
        default: break
        }
        return byName() ?? (a.id < b.id)
    }
}

@Suite struct V16PerfTests {
    static let e100k = PerfFixture.entries(100_000)
    static func withCreated(_ es: [Entry]) -> [Entry] {
        es.enumerated().map { i, e in
            Entry(url: e.url, name: e.name, kind: e.kind, size: e.size, modified: e.modified, isHidden: false, isPackage: false, mark: e.mark,
                  created: i % 5 == 0 ? nil : Date(timeIntervalSince1970: Double((i * 7) % 5_000)))
        }
    }

    @Test("V16-AC-18 load(prepared) neither sorts nor folds; visible equals the 1.5 order for every key and direction, `..` first")
    func loadPrepared() {
        let es = Self.withCreated(Self.e100k)
        for key in [SortKey.name, .date, .size, .ext, .created] {
            for asc in [true, false] {
                let spec = SortSpec(key: key, ascending: asc)
                let prepared = PaneState.prepare(es, sort: spec)
                var p = PaneState(folder: URL(fileURLWithPath: "/perf/sub"), sort: spec)
                p.load(prepared)
                #expect(p.stats == PaneState.Stats(), "\(key) \(asc): load(prepared) sorted or folded")
                let want = oldSorted(es, by: spec)
                #expect(p.visible.first?.name == "..")
                #expect(p.visible.dropFirst().map(\.id) == want.map(\.id), "\(key) \(asc)")
            }
        }
    }

    @Test("V16-AC-18 a listing prepared for another sort is re-sorted once on load, and the result is right")
    func staleSort() {
        let es = Array(Self.e100k.prefix(2_000))
        let prepared = PaneState.prepare(es, sort: SortSpec(key: .name))
        var p = PaneState(folder: URL(fileURLWithPath: "/perf/sub"), sort: SortSpec(key: .size))
        p.load(prepared)
        #expect(p.stats.sorts == 1)
        #expect(p.visible.dropFirst().map(\.id) == oldSorted(es, by: SortSpec(key: .size)).map(\.id))
    }

    @Test("V16-AC-30 every loader starts a ticket and lands through settle; no app source loads, adopts or sorts the state itself")
    func loadersSettle() throws {
        for f in ["PaneViewController.swift", "PaneViewController+Branch.swift", "SFTPPane.swift", "ZipPane.swift"] {
            let t = try V15AppSourceTests.text(f)
            #expect(t.contains("sync.loadStarted()") && t.contains("self.settle(listed, t)"), "\(f)")
        }
        for f in try FileManager.default.contentsOfDirectory(atPath: V15AppSourceTests.dir.path) where f.hasSuffix(".swift") {
            let t = try V15AppSourceTests.text(f)
            for banned in ["state.load(", "state.adopt(", "state.sort =", "loadGeneration", "sortGeneration", "pendingSort"] {
                #expect(!t.contains(banned), "\(f) contains \(banned)")
            }
        }
    }

    @Test("V16-AC-30 loadTab resets the pane's ListingSync instead of replacing it; the only ListingSync( is the stored property")
    func loadTabResets() throws {
        let lines = try V15AppSourceTests.text("PaneViewController.swift").components(separatedBy: "\n")
        let i = try #require(lines.firstIndex { $0.contains("func loadTab()") })
        let body = lines[i..<min(i + 9, lines.count)].joined(separator: "\n")
        #expect(body.contains("sync.reset(") && !body.contains("ListingSync("))
        var n = 0
        for f in try FileManager.default.contentsOfDirectory(atPath: V15AppSourceTests.dir.path) where f.hasSuffix(".swift") {
            n += try V15AppSourceTests.text(f).components(separatedBy: "ListingSync(").count - 1
        }
        #expect(n == 1)
    }

    @Test("V16-AC-23 loadTab replaces the state, so it must drop the canvas stamp (revision restarts at the same value for any folder)")
    func loadTabClearsStamp() throws {
        let t = try V15AppSourceTests.text("PaneViewController.swift")
        let lines = t.components(separatedBy: "\n")
        let i = try #require(lines.firstIndex { $0.contains("func loadTab()") })
        let body = lines[i..<min(i + 8, lines.count)].joined(separator: "\n")
        #expect(body.contains("state = PaneState(") && body.contains("canvas?.stamp = nil"))
    }

    @Test("V16-AC-18 the pane controllers prepare in Task.detached and never load raw entries")
    func sources() throws {
        for f in ["PaneViewController.swift", "PaneViewController+Branch.swift", "SFTPPane.swift", "ZipPane.swift"] {
            let t = try V15AppSourceTests.text(f)
            #expect(t.contains("prepareInput") && t.contains("prep.prepare("), "\(f)")
            #expect(!t.contains("state.load(entries)") && !t.contains("state.load(r.entries)") && !t.contains("state.load(ZipBrowser") && !t.contains("state.load(SFTP"), "\(f) loads raw entries on main")
            let lines = t.components(separatedBy: "\n")
            for (i, l) in lines.enumerated() where l.contains("prep.prepare(") {
                #expect(lines[max(0, i - 8)...i].contains { $0.contains("Task.detached") }, "\(f):\(i + 1) prepare outside Task.detached")
            }
        }
    }

    @Test("V16-AC-18 a sort-key change prepares in Task.detached under a generation guard and loads on main; the controller keeps its line budget")
    func sortOffMain() throws {
        let t = try V15AppSourceTests.text("PaneViewController+Prepare.swift")
        let lines = t.components(separatedBy: "\n")
        let i = try #require(lines.firstIndex { $0.contains("Task.detached") && $0.contains("prep.prepare(rows)") }, "sort does not prepare off main")
        #expect(lines[i].contains("prep.prepare(rows)"))
        #expect(t.contains("prepareInput: PrepareInput { sync.input(state) }") && !t.contains("state.sort"), "prepareInput must read sync.want")
        let c = try V15AppSourceTests.text("PaneViewController.swift")
        #expect(!c.contains("state.sort = state.sort.toggled"), "the controller sorts on main again")
        for f in try FileManager.default.contentsOfDirectory(atPath: V15AppSourceTests.dir.path) where f.hasSuffix(".swift") {
            #expect(!(try V15AppSourceTests.text(f).contains("state.sort = state.sort.toggled")), "\(f) sorts on main")
        }
    }

    @Test("V16-AC-18 adopt(prepared): no sort on the caller's thread, the key is taken, the cursor stays; a stale listing (sizes changed meanwhile) is re-sorted once and is right")
    func adopt() {
        let es = Array(Self.e100k.prefix(5_000))
        var p = PaneState(folder: URL(fileURLWithPath: "/perf/sub"))
        p.load(es)
        p.focus(p.visible[100].id)
        let id = p.visible[100].id
        let spec = SortSpec(key: .ext, ascending: false)
        p.adopt(PaneState.prepare(p.unfilteredEntries, sort: spec))
        #expect(p.sort == spec && p.stats.sorts == 0 && p.stats.folds == 0)
        #expect(p.visible.dropFirst().map(\.id) == oldSorted(es, by: spec).map(\.id))
        #expect(p.visible[p.cursor!].id == id)
        // stale: prepared for size with no folder sizes, while the sizes arrived on main in between
        var q = PaneState(folder: URL(fileURLWithPath: "/perf/sub"))
        q.load(es)
        let sizeSpec = SortSpec(key: .size)
        let stale = PaneState.prepare(q.unfilteredEntries, sort: sizeSpec)
        let sizes = Dictionary(uniqueKeysWithValues: es.filter { $0.kind == .directory }.enumerated().map { ($1.name, Int64(1_000 - $0)) })
        q.folderSizes = sizes
        q.adopt(stale)
        #expect(q.sort == sizeSpec && q.stats.sorts == 1, "a stale listing must be re-sorted exactly once")
        let want = PaneState.prepare(es, sort: sizeSpec, folderSizes: sizes).entries.map(\.id)
        #expect(q.visible.dropFirst().map(\.id) == want)
    }

    @Test("V16-AC-19 name order of the new sort equals the 1.5 naturalCompare order, element by element")
    func nameOrder() {
        let names = ["file 2", "File 10", "čaj", "Čaj", "caj", "a-b", "a b", "file 1", "File 1", "Ž", "z", "ž 2", "ž 10", "e\u{301}", "é", "10", "9", "09", "a", "A", "", " "]
        var es: [Entry] = []
        for (i, n) in (names + Self.e100k.prefix(30_000).map(\.name)).enumerated() {
            es.append(Entry(url: URL(fileURLWithPath: "/perf/\(i)/\(n)"), name: n, kind: i % 10 == 0 ? .directory : .file, size: 1, modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false, mark: .none, relativeDir: "\(i)"))
        }
        for asc in [true, false] {
            let spec = SortSpec(key: .name, ascending: asc)
            #expect(PaneState.prepare(es, sort: spec).entries.map(\.id) == oldSorted(es, by: spec).map(\.id))
        }
    }

    @Test("V16-AC-19 sort time scales near-linearly: 100k/10k ratio (best of 5) is far from quadratic")
    func sortRatio() {
        let small = Array(Self.e100k.prefix(10_000))
        // The bound is generous (linear = 10, n log n ≈ 12.5, quadratic = 100) so that runner noise cannot trip it.
        let t10 = PerfFixture.best(5) { _ = PaneState.prepare(small, sort: SortSpec(key: .name)) }
        let t100 = PerfFixture.best(5) { _ = PaneState.prepare(Self.e100k, sort: SortSpec(key: .name)) }
        #expect(t100 / max(t10, 0.01) < 40, "ratio \(t100 / max(t10, 0.01))")
    }

    @Test("V16-AC-20 typing a filter on 100k entries neither sorts nor folds; each result equals the 1.5 filter + sort")
    func filter() {
        var p = PaneState(folder: URL(fileURLWithPath: "/perf/sub"))
        let es = Self.e100k
        p.load(es)
        let before = p.stats
        let sortedAll = oldSorted(es, by: SortSpec(key: .name))
        for text in ["f", "fi", "fil", "file 1", "*.txt", "file ?1", "ČAJ", "čaj", "žába", "", "xyz-none"] {
            p.filter = text
            let q = FilterQuery(text)
            let want = sortedAll.filter { q.matches($0.name) }.map(\.id)
            #expect(p.visible.filter { $0.name != ".." }.map(\.id) == want, "filter \(text)")
            #expect(text.isEmpty ? p.visible.first?.name == ".." : p.visible.first?.name != "..")
        }
        for text in ["f", "fi", "fil", "file 1", "fil", "fi", "f", ""] { p.filter = text }
        #expect(p.stats == before, "filtering sorted or folded: \(p.stats)")
        #expect(FilterQuery("ČAJ").matches("čaj") && FilterQuery("ČAJ").matches(folded: FileInfo.fold("Čaj")))
    }

    @Test("V16-AC-21 20,000 cursor moves and 1,000 focus calls on 100k entries do no linear scan; the cursor stays right after filter, sort and load")
    func cursor() {
        // Ratio guard: with an O(1) cursor the cost per move/focus does not depend on the row count; a scan makes the 100k run ~100x the 1k run.
        // The bound (20x, with a 2 ms floor for timer noise) is far from both.
        func moves(_ n: Int) -> Double {
            var q = PaneState(folder: URL(fileURLWithPath: "/perf/sub")); q.load(Array(Self.e100k.prefix(n)))
            q.focus(q.visible.last!.id)
            return PerfFixture.best(2) { for _ in 0..<10_000 { q.move(.up); q.move(.down) } }
        }
        func focuses(_ n: Int) -> Double {
            var q = PaneState(folder: URL(fileURLWithPath: "/perf/sub")); q.load(Array(Self.e100k.prefix(n)))
            let ids = Array(q.visible.suffix(1_000).map(\.id))
            return PerfFixture.best(2) { for id in ids { q.focus(id) } }
        }
        let (m1, m100) = (moves(1_000), moves(100_000))
        #expect(m100 < max(m1, 2) * 20, "20,000 moves: \(m1) ms at 1k, \(m100) ms at 100k")
        let (f1, f100) = (focuses(1_000), focuses(100_000))
        #expect(f100 < max(f1, 2) * 20, "1,000 focus calls: \(f1) ms at 1k, \(f100) ms at 100k")
        var p = PaneState(folder: URL(fileURLWithPath: "/perf/sub"))
        p.load(Self.e100k)
        for _ in 0..<10_000 { p.move(.down) }
        #expect(p.cursor == 10_000)
        for _ in 0..<10_000 { p.move(.up) }
        #expect(p.cursor == 0)
        let ids = Array(p.visible.dropFirst(50_000).prefix(1_000).map(\.id))
        for id in ids { p.focus(id) }
        #expect(p.cursorEntry?.id == ids.last)
        // the cursor follows its entry through filter, sort and load changes
        let name = p.cursorEntry!.name
        p.filter = name
        #expect(p.cursorEntry?.name == name && p.visible[p.cursor!].name == name)
        p.filter = ""
        p.sort = SortSpec(key: .date)
        #expect(p.visible[p.cursor!].id == ids.last)
        p.load(Self.e100k.filter { $0.id != ids.last })
        #expect(p.cursor == 0 || p.visible[p.cursor!].id != ids.last, "the removed entry no longer holds the cursor")
        #expect(p.cursor != nil)
    }

    @Test("V16-AC-22 branch walk over 10,000 files in 1,000 folders (depth 8): all entries with their relativeDir, cancel, limit")
    func branch() throws {
        let t = try TempDir.make()
        var want = Set<String>()
        for d in 0..<1_000 {
            var rel = ""
            for lvl in 0..<(d % 8) { rel += (rel.isEmpty ? "" : "/") + "l\(lvl)_\(d % 13)" }
            rel += (rel.isEmpty ? "" : "/") + "d\(d)"
            try FileManager.default.createDirectory(at: t.url.appendingPathComponent(rel), withIntermediateDirectories: true)
            for f in 0..<10 { FileManager.default.createFile(atPath: t.url.appendingPathComponent(rel + "/f\(f).txt").path, contents: nil); want.insert(rel + "/f\(f).txt") }
        }
        let r = try BranchListing.list(root: t.url, showHidden: true)
        #expect(r.entries.count == 10_000 && r.truncated == nil)
        #expect(Set(r.entries.map(\.id)) == want)
        for e in r.entries.prefix(50) { #expect(e.relativeDir == String(e.id.dropLast(e.name.count + 1))) }
        var polls = 0
        #expect(throws: CancellationError.self) { _ = try BranchListing.list(root: t.url, showHidden: true, shouldStop: { polls += 1; return polls > 1 }) }
        #expect(try BranchListing.list(root: t.url, showHidden: true, limits: BranchLimits(items: 2_000)).truncated == .items)
        var p = PaneState(folder: t.url)
        p.load(PaneState.prepare(r.entries, sort: SortSpec(key: .name)))
        #expect(p.visible.count == 10_001 && p.stats == PaneState.Stats())
    }

    @Test("V16-AC-22 thumbnails: 100k items with a 60-item window ask `eligible` at most 60 times; the last row of the grid is right")
    func thumbnails() {
        let g = GridLayout(width: 1000, cell: 100, spacing: 0, count: 100_000)   // 10 columns, 10,000 rows
        let last = g.visibleRange(offset: 10_000 * 100 - 300, viewportHeight: 300)
        #expect(last.upperBound == 100_000 && last.lowerBound >= 99_000 - 10 * 2)
        var r = ThumbnailRequests()
        var asked = 0
        let window = 50_000..<50_060
        let out = r.update(visible: window, eligible: { _ in asked += 1; return true })
        #expect(asked <= 60 && out.start.count == 60 && out.cancel.isEmpty)
        let next = r.update(visible: 50_030..<50_090, eligible: { _ in asked += 1; return true })
        #expect(asked <= 120 && next.cancel.count == 30 && next.start.count == 30)
    }
}

@Suite struct V16CanvasSourceTests {
    @Test("V16-AC-22 canvas items are rebuilt only when the model revision changes; a cursor move redraws two cells; every input that changes an item clears the stamp")
    func canvasStamp() throws {
        let m = try V15AppSourceTests.text("PaneViewModes.swift")
        #expect(m.contains("c.stamp != state.revision") && m.contains("c.moveCursor(to: state.cursor)"))
        #expect(try V15AppSourceTests.text("ModeCanvas.swift").contains("func moveCursor(to new: Int?)"))
        for (f, what) in [("MainWindow+Cloud.swift", "cloud badges"), ("GitBadges.swift", "git badges"), ("ColorRulesSettings.swift", "colour rules"), ("MainWindowController.swift", "thumbnail size")] {
            #expect(try V15AppSourceTests.text(f).contains("canvas?.stamp = nil"), "\(f): \(what) must invalidate the items")
        }
        #expect(try V15AppSourceTests.text("PaneViewController.swift").components(separatedBy: "\n").count - 1 <= 577)
        #expect(try V15AppSourceTests.text("MainWindowController.swift").components(separatedBy: "\n").count - 1 <= 630)
    }

    @Test("V16-AC-22 PaneState.revision changes with rows and marks, not with the cursor")
    func revision() {
        var p = PaneState(folder: URL(fileURLWithPath: "/perf/sub"))
        p.load(Array(PerfFixture.entries(50)))
        let r0 = p.revision
        p.move(.down); p.move(.down); p.focus(p.visible[5].id)
        #expect(p.revision == r0, "a cursor move must not change the revision")
        p.toggleMark(advance: false)
        #expect(p.revision != r0)
        let r1 = p.revision
        p.filter = "file"
        #expect(p.revision != r1)
    }
}
