import AppKit
import SwiftUI
import KryCommanderCore

/// One connect in progress (⌘K, rail click, Trust and Connect).
struct SFTPAttempt {
    let url: ServerURL, server: RemoteServer
    let session: SFTPSession
    let pane: PaneViewController
}

/// Queue title of a remote plan (`job.sftp.<kind>` / `.one`; counted kinds go through `Plural.key`).
func remoteJobTitle(_ p: RemotePlan) -> String {
    if p.items.count == 1 { return L("job.sftp.\(p.kind.rawValue).one", p.items[0]) }
    let counted = [RemoteKind.download, .upload, .delete].contains(p.kind)
    return L(counted ? Plural.key("job.sftp.\(p.kind.rawValue)", p.items.count, locale: uiLocale) : "job.sftp.\(p.kind.rawValue)", p.items.count)
}

// SFTP panes (V15 item 1). Decisions are Core's (SFTPSession, RemotePlanner, RemoteExecutor via the queue); this file connects them to
// the window: connect and host-key sheets, review sheets, rail routing, "not available" guards and shutdown of the connections.
extension MainWindowController {
    // MARK: connect

    private func sftpSession(for server: RemoteServer) throws(CoreError) -> SFTPSession {
        if let s = sftpSessions[server] { return s }
        let dir = try ControlPathPolicy.directory(home: NSHomeDirectory(), uid: getuid(), facts: LocalSocketFS())
        return SFTPSession(server: server, directory: dir, runner: ProcessSSHRunner())
    }

    /// ⌘K, a rail click on a saved `sftp` server and `Trust and Connect` all end here. Never blocks: every ssh call runs in the session actor.
    func openSFTP(_ s: ServerURL, close: (() -> Void)? = nil) {
        guard sftpAttempt == nil else { status.stringValue = L("connect.connecting"); return }
        let server = RemoteServer(s)
        let session: SFTPSession
        do throws(CoreError) { session = try sftpSession(for: server) } catch { sftpFailed(message(for: error)); return }
        connectModel?.busy = true; connectModel?.message = nil; status.stringValue = L("connect.connecting")
        let a = SFTPAttempt(url: s, server: server, session: session, pane: active)
        sftpAttempt = (session, Task { [weak self] in
            let st = await session.connect()
            self?.sftpResult(st, a, close: close)
        })
    }

    private func sftpResult(_ st: SFTPState, _ a: SFTPAttempt, close: (() -> Void)?) {
        if st == .cancelled { connectModel?.busy = false; status.stringValue = L("network.error.cancelled"); return }   // Cancel already cleared `sftpAttempt`
        sftpAttempt = nil
        switch st {
        case .connected:
            Task { [weak self] in
                guard let login = await a.session.login else { self?.sftpFailed(L("sftp.error.other")); return }
                self?.sftpOpen(a, login: login, close: close)
            }
        case .needsHostKey(let keys):       // only the connect sheet is closed: the key sheet takes its place
            connectModel?.busy = false; close?(); connectModel = nil; status.stringValue = ""
            DispatchQueue.main.async { [weak self] in self?.askHostKey(keys, a) }
        case .failed(let e): sftpFailed(sshText(e))     // a changed key is this: a hard error, no trust button
        case .cancelled, .disconnected, .connecting: connectModel?.busy = false; status.stringValue = ""
        }
    }

    private func sftpFailed(_ text: String) {
        status.stringValue = ""
        if let m = connectModel { m.busy = false; m.message = text } else { alert(text) }
    }

    private func sftpOpen(_ a: SFTPAttempt, login: RemotePath, close: (() -> Void)?) {
        connectModel?.busy = false; close?(); connectModel = nil; status.stringValue = ""
        sftpSessions[a.server] = a.session
        var path = login
        do throws(CoreError) { path = try RemotePath(urlPath: a.url.path.removingPercentEncoding ?? a.url.path, login: login) } catch { alert(message(for: error)) }
        a.pane.enterRemote(a.server, session: a.session, path: path)
        activate(a.pane); a.pane.focus(); refreshRail()
    }

    private func askHostKey(_ keys: [HostKey], _ a: SFTPAttempt) {
        showSheet { close in
            HostKeySheet(server: a.server.display, keys: keys,
                         trust: { [weak self] in close(); self?.sftpTrust(a) }, cancel: close)
        }
    }

    private func sftpTrust(_ a: SFTPAttempt) {
        guard sftpAttempt == nil else { return }
        status.stringValue = L("connect.connecting")
        sftpAttempt = (a.session, Task { [weak self] in
            let st = await a.session.trustAndConnect()      // writes exactly the scanned lines to the app's own known_hosts, then connects strictly
            self?.sftpResult(st, a, close: nil)
        })
    }

    /// Cancel (⌘., the connect sheet's Cancel): kills the running ssh and ignores a late result.
    func cancelSFTPConnect() {
        guard let a = sftpAttempt else { return }
        a.task.cancel(); sftpAttempt = nil
        Task { await a.session.cancel() }
    }

    // MARK: disconnect

    /// A pane stopped showing `server`: with no pane left on it the connection is closed (`ssh -O exit`).
    func sftpPaneLeft(_ server: RemoteServer) {
        guard ![left, right].contains(where: { $0.remote?.server == server }), let s = sftpSessions.removeValue(forKey: server) else { return }
        Task { await s.disconnect() }
        refreshRail()
    }

    /// `/disconnect` and the rail menu: panes on the server go back to their local folder, the connection closes.
    func sftpDisconnect(_ server: RemoteServer? = nil) {
        guard let s = server ?? active.remote?.server else { return }
        for p in [left, right] where p.remote?.server == s { p.go(to: p.tabs.current.folder, record: false) }
        sftpPaneLeft(s)
    }

    /// Quit: close every master so no `ssh` is left running (the 60 s ControlPersist would keep it). Waits at most 4 s.
    func sftpShutdown() {
        let all = Array(sftpSessions.values)
        sftpSessions = [:]
        guard !all.isEmpty else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await withTaskGroup(of: Void.self) { g in for s in all { g.addTask { await s.disconnect() } } }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 4)
    }

    // MARK: copy, rename, New Folder, delete

    /// ⇧⌘C and friends when a pane shows a server: download or upload review. Move and remote → remote do not exist (ADR 0009).
    func remoteTransfer(_ kind: OperationKind, _ urls: [URL]?) {
        guard kind == .copy else { return sftpUnavailable() }
        switch (active.remote, other.remote) {
        case (.some, .some): sftpUnavailable()
        case (.some, .none): if other.zip == nil, !other.inBranch { remoteDownload(from: active, to: other.state.folder) } else { sftpUnavailable() }
        case (.none, .some): if active.zip == nil { remoteUpload(urls ?? active.targetEntries.map(\.url), to: other) } else { sftpUnavailable() }
        default: break
        }
    }

    func remoteDownload(from pane: PaneViewController, to dest: URL) {
        guard let r = pane.remote else { return }
        let targets = pane.remoteTargets, server = r.server, session = r.session
        guard !targets.isEmpty else { return }
        let policies: [String: ConflictPolicy] = ["skip": .skip, "keepBoth": .keepBoth, "replaceAll": .replaceAll]
        reviewRemote(title: L("sftp.download.title"), destination: dest.path, transport: session,
                     options: [.init(id: "skip", key: "review.policy.skip"), .init(id: "keepBoth", key: "review.policy.keepBoth"),
                               .init(id: "replaceAll", key: "review.policy.replaceAll")]) { id in
            try await RemotePlanner.download(targets, to: dest, server: server, lister: session, policy: policies[id] ?? .skip)
        }
    }

    func remoteUpload(_ urls: [URL], to pane: PaneViewController) {
        guard let r = pane.remote, !urls.isEmpty else { return }
        let server = r.server, session = r.session, dest = r.path
        reviewRemote(title: L("sftp.upload.title"), destination: server.display + dest.path, transport: session,
                     options: [.init(id: "skip", key: "review.policy.skip"), .init(id: "overwrite", key: "sftp.overwrite")]) { id in
            try await RemotePlanner.upload(urls, to: dest, server: server, lister: session, conflict: id == "overwrite" ? .overwrite : .skip)
        }
    }

    /// Plans off the main thread (listing folders over ssh), then shows the review; the plan is made again when the conflict choice changes.
    private func reviewRemote(title: String, destination: String, transport: any RemoteTransport, options: [RemoteOption],
                              make: @escaping @Sendable (String) async throws -> RemotePlan) {
        status.stringValue = L("status.working")
        let first = options.first?.id ?? ""
        Task { [weak self] in
            do {
                let plan = try await make(first)
                guard let self else { return }
                self.status.stringValue = ""
                let model = RemoteReviewModel(plan: plan, choice: first, replan: make)
                self.showSheet { close in
                    RemoteReviewSheet(model: model, title: title, destination: destination, options: options,
                                      confirm: { [weak self] p in close(); self?.ops.run(remote: p, title: remoteJobTitle(p), transport: transport) },
                                      cancel: close)
                }
            } catch { self?.status.stringValue = ""; self?.alert(sftpMessage(error)) }
        }
    }

    /// Rename and New Folder: submitting the name is the approval (ADR 0003), so no review sheet; they still run through the queue.
    func remoteRename(to name: String) {
        guard let r = active.remote, let t = active.remoteCursorTarget else { return }
        active.pendingFocus = name
        runRemote(transport: r.session) { try await RemotePlanner.rename(t, to: name, server: r.server, lister: r.session) }
    }

    func remoteMkdir(_ name: String) {
        guard let r = active.remote else { return }
        let dir = r.path
        active.pendingFocus = name
        runRemote(transport: r.session) { try await RemotePlanner.mkdir(name, in: dir, server: r.server, lister: r.session) }
    }

    private func runRemote(transport: any RemoteTransport, _ make: @escaping @Sendable () async throws -> RemotePlan) {
        status.stringValue = L("status.working")
        Task { [weak self] in
            do {
                let plan = try await make()
                self?.status.stringValue = ""
                self?.ops.run(remote: plan, title: remoteJobTitle(plan), transport: transport)
            } catch { self?.status.stringValue = ""; self?.alert(sftpMessage(error)) }
        }
    }

    /// ⌘⌫ on a server: there is no Trash, so the plan (folders expanded bottom-up) goes to the permanent-delete sheet first.
    func remoteDelete() {
        guard let r = active.remote else { return }
        let targets = active.remoteTargets, server = r.server, session = r.session
        guard !targets.isEmpty else { return }
        status.stringValue = L("status.working")
        Task { [weak self] in
            do {
                guard let login = await session.login else { throw SSHFailure(.other("login")) }
                let plan = try await RemotePlanner.delete(targets, server: server, login: login, lister: session)
                guard let self else { return }
                self.status.stringValue = ""
                self.showSheet { close in
                    RemoteDeleteSheet(plan: plan, host: server.display,
                                      confirm: { [weak self] in close(); self?.ops.run(remote: plan, title: remoteJobTitle(plan), transport: session) },
                                      cancel: close)
                }
            } catch { self?.status.stringValue = ""; self?.alert(sftpMessage(error)) }
        }
    }

    // MARK: commands that do not apply to a server

    /// True (and says so) when the active pane shows a server: the command is not available there.
    @discardableResult func sftpBlocked() -> Bool {
        guard active.remote != nil else { return false }
        sftpUnavailable(); return true
    }
    func sftpUnavailable() { status.stringValue = L("sftp.unavailable"); NSSound.beep() }

    static let notOnSFTP: Set<Selector> = [
        #selector(MainWindowController.moveToOther), #selector(MainWindowController.clone), #selector(MainWindowController.multiRename),
        #selector(MainWindowController.compareFolders), #selector(MainWindowController.branchView), #selector(MainWindowController.search),
        #selector(MainWindowController.findInFiles), #selector(MainWindowController.findDuplicates), #selector(MainWindowController.compareFiles), #selector(MainWindowController.calculateChecksum),
        #selector(MainWindowController.verifyChecksum as (MainWindowController) -> () -> Void), #selector(MainWindowController.cloudDownload),
        #selector(MainWindowController.cloudEvict), #selector(MainWindowController.quickLook as (MainWindowController) -> () -> Void),
        #selector(MainWindowController.editFile), #selector(MainWindowController.togglePreview), #selector(MainWindowController.openVSCode),
        #selector(MainWindowController.openTerminal), #selector(MainWindowController.openClaude), #selector(MainWindowController.openCodex),
        #selector(MainWindowController.zipAction), #selector(MainWindowController.pasteMove), #selector(MainWindowController.addPlace),
        #selector(MainWindowController.folderSizes), #selector(MainWindowController.goToFolder), #selector(MainWindowController.runUserCommandItem(_:)),
        #selector(MainWindowController.openWith), #selector(MainWindowController.enterPackage),
    ]
}

/// Menu items of the commands in `notOnSFTP` are disabled (with the tooltip) while the active pane shows a server.
extension MainWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleCommandLine) { item.state = workspace.commandLineVisible ? .on : .off }
        if item.action == #selector(toggleButtonBar) { item.state = workspace.buttonBar.visible ? .on : .off }
        if item.action == #selector(toggleGitColumn) { item.state = workspace.gitColumn ? .on : .off }
        if item.action == #selector(toggleHidden) { item.state = showHidden ? .on : .off }
        // field focused: item-acting keys are text edits (forwarded by commandLineVeto) or off; ⌘⌫ never trashes files
        if let a = item.action, commandLineFocused, Self.itemActing.contains(a), !Self.commandLineForwarded.contains(a) { return false }
        guard let a = item.action, Self.notOnSFTP.contains(a) else { return true }
        let remote = active.remote != nil
        item.toolTip = remote ? L("sftp.unavailable") : nil
        return !remote
    }
}

extension MainWindowController {
    /// Palette ids of the same commands (`run(command:)`), plus user commands (prefix `user.`).
    static let notOnSFTPIDs: Set<String> = ["move", "clone", "multiRename", "sync", "branchView", "search", "findInFiles", "findDuplicates", "compareFiles", "checksum",
        "verifyChecksum", "cloudDownload", "cloudEvict", "quickLook", "edit", "togglePreview", "openVSCode", "openTerminal", "openClaude", "openCodex",
        "zip", "pbMove", "addPlace", "sizes", "goTo", "openWith", "enterPackage", "ask", "aiProposal"]

    /// `KryApplication.veto`: menu keys, buttons and context items of those commands only say "not available" while a server pane is active.
    func sftpVeto(_ sel: Selector) -> Bool { active.remote != nil && Self.notOnSFTP.contains(sel) && sftpBlocked() }
}
