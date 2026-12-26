import AppKit
import KryCommanderCore

// iCloud Drive state glue (V14 item 9, ADR 0013). Decisions are Core's (`CloudState`, `CloudActions`); this only reads facts and calls the system.
extension MainWindowController {
    @objc func cloudDownload() { cloudAction(.download, active.targetEntries.map(\.url)) }
    @objc func cloudEvict() { cloudAction(.evict, active.targetEntries.map(\.url)) }

    func cloudAction(_ action: CloudAction, _ urls: [URL]) {
        guard active.zip == nil, !urls.isEmpty else { return }
        Cloud.run(action, urls) { [weak self] errors in
            guard let self else { return }
            self.left.refreshCloud(); self.right.refreshCloud()
            if let first = errors.first { self.alert(L(action == .download ? "cloud.downloadFailed" : "cloud.evictFailed", first)) }
        }
    }
}

extension PaneViewController {
    /// Re-reads the iCloud state of the visible rows off the main thread (only in an iCloud folder); while one of them
    /// transfers it runs again after 2 s, otherwise it stops (ADR 0013: no continuous polling).
    func refreshCloud() {
        cloudTask?.cancel()
        guard zip == nil, !isTree else { cloudStates = [:]; return }
        let urls = state.visible.filter { $0.name != PaneState.parentRowName }.map(\.url), folder = state.folder
        cloudTask = Task { [weak self] in
            let (states, inCloud) = await Task.detached { () -> ([URL: CloudState], Bool) in
                guard Cloud.facts(folder).isUbiquitous else { return ([:], false) }
                return (Dictionary(urls.map { ($0, Cloud.state($0)) }, uniquingKeysWith: { a, _ in a }).filter { $0.value != .local }, true)
            }.value
            guard let self, !Task.isCancelled, self.state.folder == folder else { return }
            if states != self.cloudStates { self.cloudStates = states; self.canvas?.stamp = nil; self.table.reloadData(); self.renderMode() }
            self.updateChrome()
            guard inCloud, states.values.contains(where: Cloud.isTransferring) else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self.refreshCloud() }
        }
    }

    func cloudBadge(_ e: Entry) -> String { Cloud.badge(cloudStates[e.url] ?? .local) }
}
