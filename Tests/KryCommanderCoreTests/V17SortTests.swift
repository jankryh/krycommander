import Testing
import Foundation
@testable import KryCommanderCore

/// V17 sort debt: a failed load keeps the clicked sort (AC-14, 15), and folder sizes sort off main (AC-16, 17, 18).
/// Same `Sim` as `V16SyncTests`: event by event, no timing.
@Suite @MainActor struct V17SortTests {
    /// Quiescence: once every ticket has landed or died, the shown sort is the wanted one, or there are no rows.
    private func quiescent(_ s: Sim) -> Bool { s.state.sort == s.sync.want || s.state.unfilteredEntries.isEmpty }

    @Test("V17-AC-14 F1 click, load starts, sort lands, load never lands: the click shows")
    func f1() {
        let s = Sim()
        var j1 = s.click(.ext); _ = s.load("B")
        s.land(&j1)
        #expect(s.state.sort == SortSpec(key: .ext) && s.adopts == ["A·ext"] && quiescent(s))
    }

    @Test("V17-AC-14 F2 load starts, click, load never lands, sort lands")
    func f2() {
        let s = Sim()
        _ = s.load("B"); var j1 = s.click(.ext)
        s.land(&j1)
        #expect(s.state.sort == SortSpec(key: .ext) && s.adopts == ["A·ext"] && quiescent(s))
        #expect(s.state.visible.dropFirst().map(\.id) == PaneState.prepare(Sim.rows("A", s.n), sort: SortSpec(key: .ext)).entries.map(\.id))
    }

    @Test("V17-AC-14 F3 navigating kills the pending click: no rows of the old folder come back")
    func f3() {
        let s = Sim()
        var j1 = s.click(.ext)
        s.state.enter(URL(fileURLWithPath: "/perf/sub"))
        _ = s.load("Y")
        s.land(&j1)
        #expect(s.adopts.isEmpty && s.state.unfilteredEntries.isEmpty && quiescent(s))
    }

    @Test("V17-AC-15 a load start leaves rows alone; enter bumps the epoch; a sort does not")
    func epoch() {
        var sync = ListingSync(sort: SortSpec(key: .name))
        var st = PaneState(folder: URL(fileURLWithPath: "/perf"))
        let rows = sync.rows, e0 = st.rowsEpoch
        _ = sync.loadStarted()
        #expect(sync.rows == rows)
        st.enter(URL(fileURLWithPath: "/perf/sub"))
        #expect(st.rowsEpoch != e0)
        let e1 = st.rowsEpoch
        st.sort = SortSpec(key: .ext)
        #expect(st.rowsEpoch == e1)
    }

    @Test("V17-AC-15 no exit hooks in the failure branches of the four loaders")
    func noExitHooks() throws {
        for (f, fn) in [("PaneViewController.swift", "func reload("), ("SFTPPane.swift", "func reloadRemote("),
                        ("ZipPane.swift", "func reloadZip("), ("PaneViewController+Branch.swift", "func reloadBranch(")] {
            let t = try V15AppSourceTests.text(f)
            let body = try #require(t.components(separatedBy: fn).dropFirst().first, "\(f) \(fn)")
            let end = body.range(of: "\n    func ")?.lowerBound ?? body.endIndex
            let fn = String(body[..<end])
            for branch in ["case .failure", "catch"] {
                for part in fn.components(separatedBy: branch).dropFirst() {
                    let tail = part.prefix(300)
                    #expect(!["sync.loadStarted", "sync.sortChanged", "sync.sizesChanged", "sync.reset", "sortTo("].contains { tail.contains($0) }, "\(f) \(branch)")
                }
            }
        }
    }

    @Test("V17-AC-16 setting folder sizes never sorts; sizesChanged hands out one ticket until it is adopted")
    func sizesTickets() {
        let size = SortSpec(key: .size)
        let s = Sim(n: 2_000, sort: size)
        let sorts = s.state.stats.sorts
        s.state.folderSizes = ["file 0": 5]
        #expect(s.state.stats.sorts == sorts)
        var other = ListingSync(sort: SortSpec(key: .name))
        #expect(other.sizesChanged(s.state) == nil)                    // not a size sort
        let t0 = s.sync.sizesChanged(s.state)!
        var j = Sim.Job(p: s.sync.input(s.state).prepare(s.state.unfilteredEntries), t: t0)
        #expect(s.sync.sizesChanged(s.state) == nil)                   // ticket still live
        s.land(&j); s.land(&j)
        #expect(s.adopts.count == 1)
        s.state.folderSizes = ["file 0": 6]
        #expect(s.sync.sizesChanged(s.state) != nil)                   // adopted: pending ends (epoch)
        var l = s.load("B"); s.land(&l)
        #expect(s.sync.sizesChanged(s.state) != nil)                   // a landed load ends it too
    }

    @Test("V17-AC-17 100k replica: size bursts never sort on main, one ticket and at most 2 prepares per burst, final order is right")
    func replica100k() {
        let all = PerfFixture.entries(100_000)
        let size = SortSpec(key: .size)
        var sync = ListingSync(sort: size)
        var st = PaneState(folder: URL(fileURLWithPath: "/perf"), sort: size)
        st.load(PaneState.prepare(all, sort: size))
        let dirs = all.filter { $0.kind == .directory }.map(\.name)
        let sorts = st.stats.sorts
        var next = 0
        for _ in 0..<5 {
            var tickets = 0, prepares = 0
            var job: (PreparedListing, ListingSync.Ticket)?
            for _ in 0..<10 {
                st.folderSizes[dirs[next]] = Int64(next * 7_919 % 1_000_003); next += 1
                if let t = sync.sizesChanged(st) {
                    tickets += 1; prepares += 1
                    job = (sync.input(st).prepare(st.unfilteredEntries), t)
                }
                #expect(st.stats.sorts == sorts, "sorted on main")
            }
            var (p, t) = job!
            loop: while true {
                switch sync.land(p, t, into: &st) {
                case .adopted, .dropped: break loop
                case .reprepare(let i): prepares += 1; p = i.prepare(p.entries)
                }
            }
            #expect(tickets == 1 && prepares <= 2)
            #expect(st.stats.sorts == sorts)
        }
        let want = PaneState.prepare(all, sort: size, folderSizes: st.folderSizes).entries.map(\.id)
        #expect(st.visible.dropFirst().map(\.id) == want)
    }

    @Test("V17-AC-18 the app asks for the size sort and the source keeps the call")
    func appSource() throws {
        #expect(try V15AppSourceTests.text("PaneFeatures.swift").contains("sync.sizesChanged("))
    }
}
