import Foundation

/// What a loader copies on the main thread so `PaneState.prepare` can run in `Task.detached` (V16-AC-18).
public struct PrepareInput: Sendable {
    public var sort: SortSpec
    public let folderSizes: [String: Int64], kind: @Sendable (Entry) -> String
    public func prepare(_ entries: [Entry]) -> PreparedListing { PaneState.prepare(entries, sort: sort, folderSizes: folderSizes, kind: kind) }
}

/// The load/sort state machine of one pane (V16-AC-30). Lives next to `PaneState`, not in it: a tab switch replaces
/// the state, and counters inside it would restart and collide. `land` is the only app path to `PaneState.adopt`.
public struct ListingSync: Sendable {
    /// `load == nil`: a sort of the rows on screen. A load ticket is live while no newer load started; a sort ticket
    /// while the rows on screen are the rows it sorted.
    public struct Ticket: Sendable, Equatable { let load: Int?; let rows: Int; let epoch: Int }
    public enum Landing: Sendable { case adopted, dropped, reprepare(PrepareInput) }

    /// The sort the user asked for last (the header click target).
    public private(set) var want: SortSpec
    var loads = 0, rows = 0      // bumped, never reset to 0: a tab switch must not reissue an old ticket
    var lastSort: Ticket?        // the newest sort ticket (V17-AC-16)

    public init(sort: SortSpec) { want = sort }

    /// A load start does not kill sort tickets: the rows on screen have not changed yet, so a click still lands if the load fails (V17-AC-14).
    public mutating func loadStarted() -> Ticket { loads += 1; return Ticket(load: loads, rows: rows, epoch: 0) }
    public mutating func sortChanged(to s: SortSpec, _ st: PaneState) -> Ticket {
        want = s; rows += 1
        let t = Ticket(load: nil, rows: rows, epoch: st.rowsEpoch); lastSort = t; return t
    }
    /// Folder sizes changed: one size re-sort ticket (off main), none while the last sort is pending; its re-prepare picks up later sizes (V17-AC-16).
    public mutating func sizesChanged(_ st: PaneState) -> Ticket? {
        guard want.key == .size, lastSort.map({ isLatest($0) && $0.epoch == st.rowsEpoch }) != true else { return nil }
        return sortChanged(to: want, st)
    }
    /// Tab switch: every ticket of the old tab dies.
    public mutating func reset(sort: SortSpec) { want = sort; loads += 1; rows += 1 }

    public func isLatest(_ t: Ticket) -> Bool { t.load.map { $0 == loads } ?? (t.rows == rows) }
    public func input(_ s: PaneState) -> PrepareInput { PrepareInput(sort: want, folderSizes: s.folderSizes, kind: s.kindName) }

    /// Main thread, never sorts: adopt, drop, or ask for a re-prepare off main.
    public mutating func land(_ p: PreparedListing, _ t: Ticket, into s: inout PaneState) -> Landing {
        guard isLatest(t), t.load != nil || t.epoch == s.rowsEpoch else { return .dropped }
        if p.sort != want || (want.key == .size && p.folderSizes != s.folderSizes) { return .reprepare(input(s)) }
        s.adopt(p)
        if t.load != nil { rows += 1 }      // the rows on screen changed: older sort tickets are dead
        return .adopted
    }

    /// The only re-prepare loop. true = adopted, false = dropped.
    @MainActor public static func settle(_ p: PreparedListing, _ t: Ticket,
        prepare: @Sendable (PrepareInput, [Entry]) async -> PreparedListing = { i, e in await Task.detached { i.prepare(e) }.value },
        land: @MainActor (PreparedListing, Ticket) -> Landing) async -> Bool {
        var p = p
        while true {
            switch land(p, t) {
            case .adopted: return true
            case .dropped: return false
            case .reprepare(let i): p = await prepare(i, p.entries)
            }
        }
    }
}
