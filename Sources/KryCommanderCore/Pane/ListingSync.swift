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
    public struct Ticket: Sendable, Equatable { let load: Int?; let rows: Int }
    public enum Landing: Sendable { case adopted, dropped, reprepare(PrepareInput) }

    /// The sort the user asked for last (the header click target).
    public private(set) var want: SortSpec
    var loads = 0, rows = 0      // bumped, never reset to 0: a tab switch must not reissue an old ticket

    public init(sort: SortSpec) { want = sort }

    public mutating func loadStarted() -> Ticket { loads += 1; rows += 1; return Ticket(load: loads, rows: rows) }
    public mutating func sortChanged(to s: SortSpec) -> Ticket { want = s; rows += 1; return Ticket(load: nil, rows: rows) }
    /// Tab switch: every ticket of the old tab dies.
    public mutating func reset(sort: SortSpec) { want = sort; loads += 1; rows += 1 }

    public func isLatest(_ t: Ticket) -> Bool { t.load.map { $0 == loads } ?? (t.rows == rows) }
    public func input(_ s: PaneState) -> PrepareInput { PrepareInput(sort: want, folderSizes: s.folderSizes, kind: s.kindName) }

    /// Main thread, never sorts: adopt, drop, or ask for a re-prepare off main.
    public mutating func land(_ p: PreparedListing, _ t: Ticket, into s: inout PaneState) -> Landing {
        guard isLatest(t) else { return .dropped }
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
