import Foundation
import KryCommanderCore

extension PaneViewController {
    var prepareInput: PrepareInput { sync.input(state) }

    /// Every loader and sort lands here: `ListingSync` adopts, drops or re-prepares off main (V16-AC-30). true = adopted.
    func settle(_ p: PreparedListing, _ t: ListingSync.Ticket) async -> Bool {
        await ListingSync.settle(p, t) { [weak self] p, t in
            guard let self else { return .dropped }
            return self.sync.land(p, t, into: &self.state)
        }
    }

    func sort(_ k: SortKey) { sortTo(sync.want.toggled(k)) }

    /// A sort change prepares the rows in `Task.detached` and shows them once ready (V16-AC-18).
    func sortTo(_ s: SortSpec) { prepareAndSettle(sync.sortChanged(to: s, state)) }

    func prepareAndSettle(_ t: ListingSync.Ticket) {
        let rows = state.unfilteredEntries, prep = prepareInput
        Task { [weak self] in
            let p = await Task.detached { prep.prepare(rows) }.value
            guard let self, await self.settle(p, t) else { return }
            self.refreshView()
        }
    }
}
