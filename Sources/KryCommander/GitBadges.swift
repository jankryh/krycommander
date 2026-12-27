import AppKit
import KryCommanderCore

/// App side of the Git column (V15-AC-26): runs the Core's argv through `Process` (ProcessSSHRunner is argv-only, no shell) and caches per folder.
/// Everything that decides something is in Core (`GitStatus`, `GitStatusCache`, `GitLocator`).
enum GitSupport {
    /// `xcode-select -p` never opens the install dialog; the system git shim would, so Core only gets a path that really exists.
    private struct Facts: GitFacts {
        let developer: String? = {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select"); p.arguments = ["-p"]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            guard p.terminationStatus == 0 else { return nil }
            let s = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }()
        func isDirectory(_ path: String) -> Bool { SystemGitFacts().isDirectory(path) }
        func isFile(_ path: String) -> Bool { SystemGitFacts().isFile(path) }
        func read(_ path: String) -> String? { SystemGitFacts().read(path) }
        var developerDirectory: String? { developer }
    }

    static let facts: any GitFacts = Facts()
    static let cache = GitStatusCache(candidates: GitLocator.candidates(facts), runner: ProcessSSHRunner(), facts: facts, isNetworkVolume: { url in
        (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
    })

    @MainActor static func color(_ s: GitFileState) -> NSColor {
        switch s {
        case .conflict: .systemRed
        case .modified: .systemOrange
        case .added: .systemGreen
        case .untracked: .systemTeal
        case .ignored: Theme.muted
        }
    }
}

extension PaneViewController {
    /// The folder watcher fired (a file changed in Finder or an editor): mark the folder stale first, then reload; the cache still coalesces to one run per 2 s.
    func folderChanged() {
        let folder = state.folder
        Task { await GitSupport.cache.invalidate(folder: folder); self.reload() }
    }

    /// Asks the cache (off the main thread: it is an actor and the process runs in the runner) and shows the result.
    func refreshGit() {
        gitGeneration += 1
        let gen = gitGeneration, folder = state.folder
        guard remote == nil, zip == nil, !inBranch, host?.workspace.gitColumn ?? true else { applyGit(.off, repo: nil); return }
        Task { [weak self] in
            // the folder walk and the network-volume check run in the cache actor, not on the main thread
            guard let repo = await GitSupport.cache.repo(for: folder) else {
                if let self, gen == self.gitGeneration { self.applyGit(.off, repo: nil) }
                return
            }
            guard let me = self, gen == me.gitGeneration else { return }
            me.gitWatcher.watch(URL(fileURLWithPath: repo.gitDir)) { [weak self] in   // `git add`, commit, checkout in a terminal
                guard let self else { return }
                Task { await GitSupport.cache.invalidate(repo: repo.root); self.refreshGit() }
            }
            var r = await GitSupport.cache.state(for: folder)
            if await GitSupport.cache.isStale(folder: folder) {      // an event inside the 2 s window: ask once more after it
                try? await Task.sleep(for: .seconds(GitStatusCache.minInterval + 0.1))
                r = await GitSupport.cache.state(for: folder)
            }
            guard let me = self, gen == me.gitGeneration else { return }   // weak again: the pane may be gone after the waits
            me.applyGit(r, repo: repo)
        }
    }

    private func applyGit(_ r: GitStatusResult, repo: GitRepo?) {
        switch r {
        case .off: gitStates = [:]; gitLabel = nil
        case .timedOut: gitStates = [:]; gitLabel = L("git.timedOut")
        case .status(let s, let prefix): gitStates = s.states(in: prefix); gitLabel = s.branchLabel
        }
        if repo == nil { gitWatcher.stop() }
        if case .status = r { syncGitColumn(show: true) } else { syncGitColumn(show: false) }
        canvas?.stamp = nil; table.reloadData(); updateChrome(); renderMode()
    }

    private func syncGitColumn(show: Bool) {
        let existing = table.tableColumn(withIdentifier: .init("git"))
        if !show { if let c = existing { table.removeTableColumn(c) }; return }
        guard existing == nil else { return }
        let c = NSTableColumn(identifier: .init("git")); c.width = 34; c.minWidth = 28; c.maxWidth = 400
        let h = ThemedHeaderCell(); h.set(title: L("col.git"), right: false); c.headerCell = h
        c.resizingMask = [.userResizingMask]   // drag like the other extra columns
        table.addTableColumn(c)
        if let from = table.tableColumns.firstIndex(where: { $0 === c }), from != 2 { table.moveColumn(from, toColumn: 2) }   // right after Name
    }

    func gitState(_ e: Entry) -> GitFileState? { remote == nil ? gitStates[e.name] : nil }
    func gitBadge(_ e: Entry) -> String { gitState(e).map { " " + $0.letter } ?? "" }

    func gitCell(_ e: Entry, _ text: NSTextField) {
        guard let s = gitState(e), e.name != PaneState.parentRowName else { text.stringValue = ""; return }
        text.stringValue = s.letter; text.textColor = GitSupport.color(s); text.font = Theme.monoBold
        text.toolTip = L(s.localizationKey)
    }
}
