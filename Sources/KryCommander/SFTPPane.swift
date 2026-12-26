import AppKit
import KryCommanderCore

/// Browse state of a pane that shows a server folder as a virtual folder (V15 item 1), like `ZipView` for an archive.
/// Decisions are Core's (`SFTPSession`, `SFTPBrowser`, `RemotePlanner`); this file wires them to the pane.
/// The pane never records server folders in the tab history, so a saved workspace only ever holds local folders (ADR 0009: SFTP tabs are not restored).
struct RemoteView {
    let server: RemoteServer
    let session: SFTPSession
    var path: RemotePath
    var settled: RemotePath?            // last folder that listed fine: a failed listing goes back there
    var listing: SFTPListing.Result?    // raw rows of `path`: maps pane entries back to names and safety flags
    var task: Task<Void, Never>?        // running listing: cancelled when the pane moves on
}

/// Text for an ssh / sftp failure: the localized class, plus the ssh message for `other`.
func sshText(_ e: SSHError) -> String { L(e.localizationKey) + (e.detail.map { "\n" + $0 } ?? "") }

/// Text for anything the planner, the session or the executor throws.
func sftpMessage(_ e: any Error) -> String {
    if let f = e as? SSHFailure { return sshText(f.error) + (f.path.isEmpty ? "" : "\n" + RemoteName.escaped(f.path)) }
    if let c = e as? CoreError { return message(for: c) }
    return e.localizedDescription
}

/// `Host` aliases of `~/.ssh/config` for the ⌘K sheet. Core parses (`SSHConfigHosts`); this only reads the files. Call it off the main thread.
enum SSHConfigFile {
    static func hosts() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let ssh = home.appendingPathComponent(".ssh")
        guard let text = try? String(contentsOf: ssh.appendingPathComponent("config"), encoding: .utf8) else { return [] }
        return SSHConfigHosts.parse(text) { pattern in
            let p = pattern.hasPrefix("/") ? pattern : pattern.hasPrefix("~/") ? home.path + "/" + String(pattern.dropFirst(2)) : ssh.path + "/" + pattern
            var g = glob_t()
            defer { globfree(&g) }
            guard glob(p, 0, nil, &g) == 0 else { return [] }
            return (0..<min(Int(g.gl_pathc), 50)).compactMap { i in
                g.gl_pathv[i].flatMap { try? String(contentsOfFile: String(cString: $0), encoding: .utf8) }
            }
        }
    }
}

extension PaneViewController {
    /// Shows `path` on a connected server in this pane.
    func enterRemote(_ server: RemoteServer, session: SFTPSession, path: RemotePath) {
        let old = remote?.server
        remote?.task?.cancel(); zip?.listing?.cancel(); zip = nil
        if inBranch { endBranch() }
        sizeTask?.cancel(); sizing = []; partialSizes = []
        remote = RemoteView(server: server, session: session, path: path)
        state.enter(server.url(path)); table.reloadData()
        applyMode(); reloadRemote(); onTabsChanged?()
        if let old, old != server { host?.sftpPaneLeft(old) }
    }

    /// Back to the real folder of the tab. The window disconnects the server when no pane shows it any more.
    func leaveRemote() {
        guard let r = remote else { return }
        r.task?.cancel(); remote = nil
        applyMode()
        host?.sftpPaneLeft(r.server)
    }

    func remoteGo(_ path: RemotePath, focus name: String? = nil) {
        guard let server = remote?.server else { return }
        remote?.path = path; remote?.listing = nil
        state.enter(server.url(path)); table.reloadData()
        reloadRemote(focus: name); onTabsChanged?()
    }

    func reloadRemote(focus name: String? = nil) {
        guard let r = remote else { return }
        loadGeneration += 1
        let gen = loadGeneration, dir = r.path, server = r.server, session = r.session, hidden = showHidden, prep = prepareInput
        r.task?.cancel(); watcher.stop()      // no change notifications from a server: ⌘R reloads
        let task = Task { [weak self] in
            let listing: SFTPListing.Result
            do { listing = try await session.list(dir) }       // actor + subprocess: never on the main thread
            catch {
                guard let self, gen == self.loadGeneration, !(error is CancellationError) else { return }
                self.host?.alert(sftpMessage(error))
                if let back = self.remote?.settled { if back != dir { self.remoteGo(back) } }
                else { self.go(to: self.tabs.current.folder, record: false) }      // the first listing failed: leave
                return
            }
            guard let self, gen == self.loadGeneration, !Task.isCancelled else { return }
            self.remote?.listing = listing; self.remote?.settled = dir
            let listed = await Task.detached { prep.prepare(SFTPBrowser.entries(listing, at: dir, server: server, showHidden: hidden)) }.value
            guard gen == self.loadGeneration, !Task.isCancelled, let prepared = await self.current(listed, gen: gen), !Task.isCancelled else { return }
            self.state.load(prepared)
            if let n = name ?? self.pendingFocus { self.state.focus(n) }
            if self.pendingFocus.map({ n in prepared.entries.contains { $0.name == n } }) == true { self.pendingFocus = nil }
            self.table.reloadData(); self.syncTableCursorPublic(); self.updateChrome()
            if listing.unsafeDropped > 0 { self.onStatus?(L("sftp.dropped", listing.unsafeDropped)) }
        }
        remote?.task = task
    }

    /// Return / double click on a server row: folders (and links, which may point to one) are entered, `..` goes up, files are not opened.
    func remoteActivate() {
        if state.isOnParentRow { remoteUp(); return }
        guard let t = remoteCursorTarget else { return }
        guard t.kind == .directory || t.kind == .symlink else { onStatus?(L("sftp.openHint")); return }
        guard t.safety == .ok else { onStatus?(L("sftp.unsafeName")); return }
        remoteGo(t.path)
    }

    func remoteUp() {
        guard let r = remote, !r.path.isRoot else { return }
        remoteGo(r.path.parent, focus: RemoteName.escaped(r.path.name))
    }

    /// Marked rows (or the cursor row) as Core targets, with the safety flag of the raw listing row.
    var remoteTargets: [RemoteTarget] {
        guard let r = remote, let l = r.listing else { return [] }
        let rows = Dictionary(l.items.compactMap { i in (try? r.path.appending(i.name)).map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
        return state.targets.compactMap { e in
            guard let p = r.server.path(of: e.url), let i = rows[p] else { return nil }
            return RemoteTarget(path: p, kind: i.kind, size: i.size, modified: i.modified, safety: i.safety)
        }
    }

    var remoteCursorTarget: RemoteTarget? {
        guard let e = state.cursorEntry, let r = remote, let l = r.listing, let p = r.server.path(of: e.url),
              let i = l.items.first(where: { (try? r.path.appending($0.name)) == p }) else { return nil }
        return RemoteTarget(path: p, kind: i.kind, size: i.size, modified: i.modified, safety: i.safety)
    }
}
