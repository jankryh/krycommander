import AppKit
import KryCommanderCore

/// Cancel flag shared with the listing thread (the walk polls it once per folder).
final class BranchCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func cancel() { lock.withLock { flag = true } }
}

/// Branch view (V14 item 4): all files of the subtree in one list. Listing, limits and ids are Core (`BranchListing`, `Entry.id`).
extension PaneViewController {
    var inBranch: Bool { branchRoot != nil }

    /// ⌘B / `/branch`: on for the current folder, off again (Esc, navigation and ⌘B leave it).
    @objc func toggleBranch() {
        guard zip == nil, !isTree else { return }
        if inBranch { endBranch(); state.enter(state.folder); reload(); return }
        branchRoot = state.folder
        let col = NSTableColumn(identifier: .init("path")); col.width = 200; col.minWidth = 60
        let h = ThemedHeaderCell(); h.set(title: L("col.path"), right: false); col.headerCell = h
        table.addTableColumn(col)
        if let from = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "path" }) { table.moveColumn(from, toColumn: 2) }
        state.enter(state.folder)
        reload()
    }

    /// Leaves the mode without reloading (the caller does that); also cancels a listing in flight.
    func endBranch() {
        branchCancel?.cancel(); branchTask = nil; branchRoot = nil; branchNote = ""
        if let c = table.tableColumn(withIdentifier: .init("path")) { table.removeTableColumn(c) }
    }

    func reloadBranch() {
        guard let root = branchRoot else { return }
        branchCancel?.cancel()
        let cancel = BranchCancel(); branchCancel = cancel
        loadGeneration += 1
        let gen = loadGeneration, hidden = showHidden, prep = prepareInput
        branchNote = " · " + L("branch.title") + " …"
        updateChrome()
        branchTask = Task { [weak self] in
            let result = await Task.detached { () -> Result<(BranchResult, PreparedListing), any Error> in
                do { let r = try BranchListing.list(root: root, showHidden: hidden, shouldStop: { cancel.value }); return .success((r, prep.prepare(r.entries))) }
                catch { return .failure(error) }
            }.value
            guard let self, gen == self.loadGeneration, self.branchRoot == root else { return }
            self.branchTask = nil
            switch result {
            case .success(let (r, listed)):
                guard let prepared = await self.current(listed, gen: gen), self.branchRoot == root else { return }
                var note = " · " + L("branch.title")
                if let t = r.truncated { note += " · " + L(t == .items ? "branch.truncated.items" : "branch.truncated.depth") }
                if r.unreadable > 0 { note += " · " + L(Plural.key("branch.unreadable", r.unreadable, locale: uiLocale), r.unreadable) }
                self.branchNote = note
                self.state.load(prepared)
                self.refreshView()
            case .failure(let e):
                self.endBranch(); self.refreshView()
                if let c = e as? CoreError { self.onError?(c) }   // a cancelled listing is silent
            }
        }
    }
}
