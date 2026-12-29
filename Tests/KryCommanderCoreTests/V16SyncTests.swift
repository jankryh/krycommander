import Testing
import Foundation
@testable import KryCommanderCore

/// V16-AC-30: the load/sort state machine, driven event by event with no timing. Each listing is prepared with the
/// `PrepareInput` captured at its event, exactly as the app does; `land` is the only thing that touches the state.
@MainActor final class Sim {
    struct Job { var p: PreparedListing; let t: ListingSync.Ticket }

    static let base = PerfFixture.entries(10_000)
    static let folder = URL(fileURLWithPath: "/perf")
    /// `n` common rows plus one marker file that names the listing (a "new file" the user must see).
    static func rows(_ tag: String, _ n: Int) -> [Entry] {
        Array(base.prefix(n)) + [Entry(url: folder.appendingPathComponent("mark-\(tag)"), name: "mark-\(tag)", kind: .file, size: 1,
                                       modified: Date(timeIntervalSince1970: 1_700_000_000), isHidden: false, isPackage: false, mark: .none)]
    }

    var sync = ListingSync(sort: SortSpec(key: .name))
    var state: PaneState
    var adopts: [String] = [], repreps = 0, prepares = 0
    let n: Int

    init(n: Int = 2_000, sort: SortSpec = SortSpec(key: .name)) {
        self.n = n
        state = PaneState(folder: Self.folder, sort: sort)
        sync.reset(sort: sort)                 // the app does this in init
        state.load(Self.rows("A", n))
    }

    var tag: String { state.unfilteredEntries.first { $0.name.hasPrefix("mark-") }.map { String($0.name.dropFirst(5)) } ?? "" }

    func load(_ tag: String) -> Job { let t = sync.loadStarted(); return Job(p: sync.input(state).prepare(Self.rows(tag, n)), t: t) }
    func click(_ k: SortKey) -> Job { let t = sync.sortChanged(to: sync.want.toggled(k), state); return Job(p: sync.input(state).prepare(state.unfilteredEntries), t: t) }
    func newTab(sort: SortSpec) { state = PaneState(folder: Self.folder, sort: sort); sync.reset(sort: sort) }

    func landOnce(_ p: PreparedListing, _ t: ListingSync.Ticket) -> ListingSync.Landing {
        let before = state.stats.sorts
        let r = sync.land(p, t, into: &state)
        #expect(state.stats.sorts == before, "land sorted on the main thread")
        switch r {
        case .adopted: adopts.append("\(tag)·\(state.sort.key)")
        case .reprepare: repreps += 1
        case .dropped: break
        }
        return r
    }
    /// One landing; a re-prepare answer is carried out off main and stored back in the job.
    func land(_ j: inout Job) {
        if case .reprepare(let i) = landOnce(j.p, j.t) { j.p = i.prepare(j.p.entries) }
    }
}

struct Order: Sendable, CustomTestStringConvertible {
    let id: String, start: SortSpec, rows: String, sort: SortSpec, adopts: [String], repreps: Int, sizes: Bool
    let run: @MainActor @Sendable (Sim) -> Void
    var testDescription: String { id }
    init(_ id: String, start: SortSpec = SortSpec(key: .name), rows: String, sort: SortKey, adopts: [String], repreps: Int, sizes: Bool = false,
         run: @escaping @MainActor @Sendable (Sim) -> Void) {
        self.id = id; self.start = start; self.rows = rows; self.sort = SortSpec(key: sort); self.adopts = adopts; self.repreps = repreps; self.sizes = sizes; self.run = run
    }

    static let r3x: @MainActor @Sendable (Sim) -> Void = { s in        // O2: the click lands well after the load started
        var l1 = s.load("B"), j1 = s.click(.ext)
        s.land(&l1); s.land(&l1); s.land(&j1)
    }
    static let r3w: @MainActor @Sendable (Sim) -> Void = { s in        // O3: the load starts after the click
        var j1 = s.click(.ext), l1 = s.load("B")
        s.land(&j1); s.land(&l1)
    }

    static let all: [Order] = [
        Order("O1 round-2", rows: "B", sort: .ext, adopts: ["A·ext", "B·ext"], repreps: 1) { s in
            var l1 = s.load("B"), j1 = s.click(.ext)
            s.land(&j1); s.land(&l1); s.land(&l1)
        },
        Order("O2 R3-X", rows: "B", sort: .ext, adopts: ["B·ext"], repreps: 1, run: r3x),
        Order("O2b R3-X, J1 between", rows: "B", sort: .ext, adopts: ["A·ext", "B·ext"], repreps: 1) { s in
            var l1 = s.load("B"), j1 = s.click(.ext)
            s.land(&l1); s.land(&j1); s.land(&l1)
        },
        Order("O3 R3-W", rows: "B", sort: .ext, adopts: ["A·ext", "B·ext"], repreps: 0, run: r3w),
        Order("O3b R3-W, L1 first", rows: "B", sort: .ext, adopts: ["B·ext"], repreps: 0) { s in
            var j1 = s.click(.ext), l1 = s.load("B")
            s.land(&l1); s.land(&j1)
        },
        Order("O4 clicks during a re-prepare", rows: "B", sort: .date, adopts: ["A·date", "B·date"], repreps: 2) { s in
            var l1 = s.load("B"), j1 = s.click(.ext)
            s.land(&l1)
            var j2 = s.click(.size), j3 = s.click(.date)
            s.land(&l1); s.land(&j1); s.land(&j2); s.land(&j3); s.land(&l1)
        },
        Order("O5 load during a re-prepare", rows: "C", sort: .ext, adopts: ["A·ext", "C·ext"], repreps: 1) { s in
            var l1 = s.load("B"), j1 = s.click(.ext)
            s.land(&l1)
            var l2 = s.load("C")
            s.land(&l1); s.land(&j1); s.land(&l2)
        },
        Order("O6 size sort, sizes arrive", rows: "A", sort: .size, adopts: ["A·size"], repreps: 1, sizes: true) { s in
            var j1 = s.click(.size)
            s.state.folderSizes = ["file 0": 5]
            s.land(&j1); s.land(&j1)
        },
        Order("O6b size sort with a load, sizes change", start: SortSpec(key: .size), rows: "B", sort: .size, adopts: ["B·size"], repreps: 1, sizes: true) { s in
            var l1 = s.load("B")
            s.state.folderSizes = ["file 0": 5]
            s.land(&l1); s.land(&l1)
        },
        Order("O7 tab switch", rows: "D2", sort: .date, adopts: ["D2·date"], repreps: 0) { s in
            _ = s.load("B0")                    // two loads before the switch: with counters zeroed, L1 collides with L3
            var l1 = s.load("B"), j1 = s.click(.ext)
            s.newTab(sort: SortSpec(key: .date))
            var l2 = s.load("D"), l3 = s.load("D2")
            s.land(&l3); s.land(&l1); s.land(&j1); s.land(&l2)
        },
        Order("O8 fast clicks", rows: "A", sort: .date, adopts: ["A·date"], repreps: 0) { s in
            var j1 = s.click(.ext), j2 = s.click(.size), j3 = s.click(.date)
            s.land(&j2); s.land(&j3); s.land(&j1)
        },
        Order("O9 older reload lands last", rows: "C", sort: .name, adopts: ["C·name"], repreps: 0) { s in
            var l1 = s.load("B"), l2 = s.load("C")
            s.land(&l2); s.land(&l1)
        },
        Order("O10 navigate during a sort", rows: "Y", sort: .ext, adopts: ["Y·ext"], repreps: 0) { s in
            var j1 = s.click(.ext)
            s.state.enter(URL(fileURLWithPath: "/perf/sub"))
            var l1 = s.load("Y")
            s.land(&j1); s.land(&l1)
        },
    ]
}

@Suite @MainActor struct V16SyncTests {
    @Test("V16-AC-30 event orders: final rows, sort, adopt sequence, re-prepares; land never sorts", arguments: Order.all)
    func orders(_ o: Order) {
        let s = Sim(sort: o.start)
        o.run(s)
        let want = PaneState.prepare(Sim.rows(o.rows, s.n), sort: o.sort, folderSizes: s.state.folderSizes, kind: s.state.kindName).entries
        #expect(s.state.sort == o.sort)
        #expect(s.state.visible.dropFirst().map(\.id) == want.map(\.id))
        #expect(s.adopts == o.adopts)
        #expect(s.repreps == o.repreps)
        #expect(s.state.folderSizes.isEmpty == !o.sizes)
    }

    @Test("V16-AC-30 R3-X and R3-W at 10k rows: the new file is visible, the main-side call never sorts", arguments: [Order.r3x, Order.r3w])
    func replicas10k(_ run: @MainActor @Sendable (Sim) -> Void) {
        let s = Sim(n: 10_000)
        let sorts = s.state.stats.sorts
        run(s)
        #expect(s.state.visible.contains { $0.name == "mark-B" }, "the new file is hidden")
        #expect(s.state.sort == SortSpec(key: .ext) && s.state.stats.sorts == sorts)
        let want = PaneState.prepare(Sim.rows("B", 10_000), sort: SortSpec(key: .ext)).entries
        #expect(s.state.visible.dropFirst().map(\.id) == want.map(\.id))
    }

    private func settle(_ s: Sim, _ j: Sim.Job, hook: @escaping @MainActor @Sendable (Sim, Int) -> Void = { _, _ in }) async -> Bool {
        await ListingSync.settle(j.p, j.t, prepare: { i, e in
            await MainActor.run { s.prepares += 1; hook(s, s.prepares) }
            return i.prepare(e)
        }, land: { p, t in s.prepares > 4 ? .dropped : s.landOnce(p, t) })   // bounded: a loop mutant fails instead of hanging
    }

    @Test("V16-AC-30 S1 settle re-prepares once")
    func s1() async {
        let s = Sim()
        let l1 = s.load("B"); _ = s.click(.ext)
        #expect(await settle(s, l1))
        #expect(s.tag == "B" && s.state.sort == SortSpec(key: .ext) && s.prepares == 1)
        #expect(s.state.visible.dropFirst().map(\.id) == PaneState.prepare(Sim.rows("B", s.n), sort: SortSpec(key: .ext)).entries.map(\.id))
    }

    @Test("V16-AC-30 S2 a click during the re-prepare costs one more pass")
    func s2() async {
        let s = Sim()
        let l1 = s.load("B"); _ = s.click(.ext)
        #expect(await settle(s, l1) { s, n in if n == 1 { _ = s.click(.date) } })
        #expect(s.tag == "B" && s.state.sort == SortSpec(key: .date) && s.prepares == 2 && s.adopts == ["B·date"])
    }

    @Test("V16-AC-30 S3 a newer load during the re-prepare drops the listing and leaves the state alone")
    func s3() async {
        let s = Sim()
        let l1 = s.load("B"); _ = s.click(.ext)
        #expect(await settle(s, l1) { s, n in if n == 1 { _ = s.sync.loadStarted() } } == false)
        #expect(s.tag == "A" && s.state.sort == SortSpec(key: .name) && s.adopts.isEmpty && s.prepares == 1)
    }
}
