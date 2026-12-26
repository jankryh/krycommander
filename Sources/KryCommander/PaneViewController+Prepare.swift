import Foundation
import KryCommanderCore

/// What a loader copies on the main thread so `PaneState.prepare` can run in `Task.detached` (V16-AC-18).
struct PrepareInput: Sendable {
    var sort: SortSpec; let folderSizes: [String: Int64], kind: @Sendable (Entry) -> String
    func prepare(_ entries: [Entry]) -> PreparedListing { PaneState.prepare(entries, sort: sort, folderSizes: folderSizes, kind: kind) }
}

extension PaneViewController {
    var prepareInput: PrepareInput { PrepareInput(sort: state.sort, folderSizes: state.folderSizes, kind: state.kindName) }
}

extension PaneViewController {
    /// Every loader passes its listing through here before `state.load`: one prepared for an older sort (a header click
    /// landed meanwhile) is re-prepared in `Task.detached`, so `load` never sorts on main. nil = a newer load superseded it.
    func current(_ p: PreparedListing, gen: Int) async -> PreparedListing? {
        var p = p
        while !state.isCurrent(p) {
            let prep = prepareInput, rows = p.entries
            p = await Task.detached { prep.prepare(rows) }.value
            guard gen == loadGeneration else { return nil }
        }
        return p
    }

    /// A sort-key change re-prepares the rows in `Task.detached` and loads them on main (V16-AC-18); the new key shows once they are ready.
    func sort(_ k: SortKey) {
        let spec = (pendingSort ?? state.sort).toggled(k)
        pendingSort = spec; sortGeneration += 1
        applySort(spec)
    }

    private func applySort(_ spec: SortSpec) {
        let gen = sortGeneration, loads = loadGeneration, entries = state.unfilteredEntries
        var p = prepareInput; p.sort = spec
        let prep = p   // a let: a captured var cannot cross into Task.detached
        Task { [weak self] in
            let prepared = await Task.detached { prep.prepare(entries) }.value
            guard let self, gen == self.sortGeneration else { return }
            if loads != self.loadGeneration { self.applySort(spec); return }   // the rows were replaced meanwhile: prepare the new ones
            self.pendingSort = nil
            self.state.adopt(prepared)
            self.refreshView()
        }
    }
}
