import AppKit
import SwiftUI
import KryCommanderCore
@preconcurrency import QuickLookUI

@MainActor final class QuickLookController: NSObject, @preconcurrency QLPreviewPanelDataSource {
    var currentURL: () -> URL? = { nil }
    func toggle() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.orderOut(nil) } else { panel.dataSource = self; panel.makeKeyAndOrderFront(nil) }
    }
    func refresh() { if QLPreviewPanel.shared()?.isVisible == true { QLPreviewPanel.shared()?.reloadData() } }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { currentURL() == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { currentURL() as NSURL? }
}

@MainActor final class MainWindowController: NSWindowController, NSWindowDelegate {
    let left: PaneViewController, right: PaneViewController
    let ops = OperationsController()
    let ql = QuickLookController(), commandBar = CommandLineBar(), buttonBar = ButtonBarView(), arrowLayer = TransferArrowView()
    let status = themedLabel("", color: Theme.secondary)
    private let freeSpace = themedLabel(color: Theme.muted)
    let jobsButton = NSButton(title: "", target: nil, action: nil)
    var jobsPopover: NSPopover?
    var syncWindow: NSWindow?
    var diffWindows: [NSWindow] = []
    // Network locations (item 5)
    let mounter = NetworkMounter()
    var connectModel: ConnectModel?
    // SFTP panes (V15 item 1, MainWindow+SFTP.swift)
    var sftpSessions: [RemoteServer: SFTPSession] = [:]
    var sftpAttempt: (session: SFTPSession, task: Task<Void, Never>)?
    var volumeFacts: [VolumeFacts] = []
    var discoveredServers: [ServerURL] = []
    let bonjour = BonjourBrowser()
    let volumeQueue = DispatchQueue(label: "volumes", qos: .utility)
    var volumeObservers: [any NSObjectProtocol] = []
    private(set) var active: PaneViewController
    var other: PaneViewController { active === left ? right : left }
    let split = NSSplitView()
    let planner = Planner(canClone: volumeSupportsFileCloning)
    let preview = PreviewPane()
    var previewOn = false
    var editors: [EditorWindowController] = []
    let usage: Usage
    let ai = AIController()
    var showHidden = false
    var automationThrottle = AutomationThrottle()   // krycommander:// requests (MainWindow+Automation.swift)
    let store = WorkspaceStore()
    let journal: Journal?
    var workspace: WorkspaceState
    /// Set by the app delegate: re-arms the automatic update check when the Settings toggle changes.
    var onUpdatesChanged: (() -> Void)?
    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let ws = store.load(home: home)
        workspace = ws
        left = PaneViewController(tabs: ws.left, isLeft: true); right = PaneViewController(tabs: ws.right, isLeft: false)
        journal = try? Journal(directory: store.directory)
        usage = Usage(base: store.directory)
        active = left
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 650),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "KryCommander"; w.center(); w.setFrameAutosaveName("main")
        w.titlebarAppearsTransparent = true   // flat title bar; content runs under it (the 28 pt top inset in the layout)
        super.init(window: w)
        split.isVertical = true; split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(left.view); split.addArrangedSubview(right.view)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0); split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        status.translatesAutoresizingMaskIntoConstraints = false
        let root = BoxView(); root.fill = Theme.appBg; w.contentView = root
        let actions = Self.actionBar(target: self)
        let bar = BoxView(); bar.fill = Theme.headerBg; bar.edges = [.top]; bar.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(status); bar.addSubview(freeSpace); bar.addSubview(jobsButton); setupJobsButton()
        let titleBand = TitleBarBand(); titleBand.translatesAutoresizingMaskIntoConstraints = false
        for v in [titleBand, split, actions, bar, railHost] { root.addSubview(v) }; installCommandLine(in: root, above: actions); installButtonBar(in: root); installArrow(in: root)
        NSLayoutConstraint.activate([titleBand.topAnchor.constraint(equalTo: root.topAnchor), titleBand.heightAnchor.constraint(equalToConstant: 28),
                                     titleBand.leadingAnchor.constraint(equalTo: root.leadingAnchor), titleBand.trailingAnchor.constraint(equalTo: root.trailingAnchor)])
        railHost.translatesAutoresizingMaskIntoConstraints = false
        railWidthConstraint = railHost.widthAnchor.constraint(equalToConstant: 0)
        railHost.addSubview(railBox); railBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            railHost.topAnchor.constraint(equalTo: buttonBar.bottomAnchor), railHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            railHost.bottomAnchor.constraint(equalTo: actions.topAnchor), railWidthConstraint!,
            railBox.topAnchor.constraint(equalTo: railHost.topAnchor), railBox.bottomAnchor.constraint(equalTo: railHost.bottomAnchor),
            railBox.leadingAnchor.constraint(equalTo: railHost.leadingAnchor), railBox.trailingAnchor.constraint(equalTo: railHost.trailingAnchor),
            split.topAnchor.constraint(equalTo: buttonBar.bottomAnchor), split.leadingAnchor.constraint(equalTo: railHost.trailingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor), split.bottomAnchor.constraint(equalTo: commandBar.topAnchor),
            actions.leadingAnchor.constraint(equalTo: root.leadingAnchor), actions.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor), bar.heightAnchor.constraint(equalToConstant: 24),
            status.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10), status.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            freeSpace.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10), freeSpace.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            jobsButton.trailingAnchor.constraint(equalTo: freeSpace.leadingAnchor, constant: -8), jobsButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: jobsButton.leadingAnchor, constant: -8),
        ])
        root.layoutSubtreeIfNeeded()
        split.setPosition(root.bounds.width / 2, ofDividerAt: 0)   // equal halves at start
        w.delegate = self
        for p in [left, right] {
            p.onActivate = { [weak self] in self?.activate($0) }
            p.host = self
            p.onSwitchPane = { [weak self] in self?.switchPane() }
            p.onVolumes = { [weak self] pane, anchor in self?.showVolumePopup(for: pane, from: anchor) }
            p.onCursorChange = { [weak self] in self?.ql.refresh(); self?.syncPreview() }
            p.onUnhandledKey = { [weak self] k in self?.usage.log(.unhandledKey(k)) }
            p.onDrop = { [weak self, weak p] urls, kind in
                guard let p else { return }
                if p.remote != nil { self?.remoteUpload(urls, to: p) } else { self?.review(kind, urls, into: p.state.folder) }
            }
            p.onError = { [weak self] e in self?.alert(message(for: e)) }
            p.onNavigate = { [weak self] url in self?.workspace.recent.visitFolder(url); self?.updateCommandLinePrompt() }
            p.onTabsChanged = { [weak self] in self?.persist(); self?.updateCommandLinePrompt() }
            p.onStatus = { [weak self] in self?.status.stringValue = $0 }
            p.onRename = { [weak self] name, url in self?.renameTo(name, url) }
            p.onZipOpen = { [weak self] a, m in self?.openZipMember(a, m) }
            p.onZipDrop = { [weak self] urls, archive in self?.reviewInsert(urls, into: archive) }
            p.onOpenFile = { [weak self] url in self?.workspace.recent.touchFile(url); self?.persist() }
        }
        Theme.applyZoom(workspace.zoom); Theme.applyAccent(workspace.accent); buttonBar.refreshAccent()
        applyAppearance(); for p in [left, right] { p.applyZoom() }
        applyRail(); installRailControls()
        watchVolumes()
        applyDiscovery()
        ops.onStatus = { [weak self] in self?.status.stringValue = $0 }
        ops.journal = journal
        ops.onJobs = { [weak self] in self?.jobsChanged($0) }
        ops.onFinished = { [weak self] in self?.left.reload(); self?.right.reload(); self?.updateFreeSpace() }
        ops.onError = { [weak self] in self?.alert($0) }
        ql.currentURL = { [weak self] in self?.active.cursorURL.flatMap { $0.isFileURL && !Cloud.isPlaceholder($0) ? $0 : nil } }   // Quick Look would download a placeholder (ADR 0013)
        errorReporter = { [weak self] key in Task { @MainActor in self?.usage.log(.error(key: key)) } }
        KryApplication.onAction = { [weak self] sel, sender in self?.logAction(sel, sender: sender) }
        KryApplication.veto = { [weak self] sel, sender in (self?.commandLineVeto(sel, from: sender) ?? false) || (self?.sftpVeto(sel) ?? false) }
        left.reload(); right.reload()
        left.isActive = true; updateFreeSpace()
        DispatchQueue.main.async { self.left.focus() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func activate(_ p: PaneViewController) { active = p; updateCommandLinePrompt(); left.isActive = p === left; right.isActive = p === right; updateFreeSpace(); layoutPreview() }
    func switchPane() { let n = other; activate(n); n.focus() }

    func alert(_ text: String) { showAlert(text) }
    private func showAlert(_ text: String) { let a = NSAlert(); a.messageText = text; a.beginSheetModal(for: window!) }

    // MARK: reviewed operations

    func review(_ kind: OperationKind, _ sources: [URL], into folder: URL) {
        guard folder.isFileURL else { sftpUnavailable(); return }      // a server folder is never a local destination
        // M1-AC-34: one source copied into its own folder asks (Core probe under stopOnConflict) instead of silently duplicating.
        if kind == .copy, sources.count == 1, FileIdentity.isSelfCopy(source: sources[0], into: folder) {
            do throws(CoreError) { _ = try planner.copy(sources, into: folder, policy: .stopOnConflict) }
            catch { if case .selfTarget(let suggested) = error { askSelfCopyName(sources[0], suggested); return } }
        }
        do { present(try DropRules.plan(kind, sources, into: folder, planner: planner)) }
        catch { alert(message(for: error)) }
    }

    /// Rename (continues through the normal review) or Cancel (nothing was planned or written).
    private func askSelfCopyName(_ source: URL, _ suggested: String) {
        showSheet { close in
            SelfCopySheet(name: suggested, rename: { [weak self] n in
                close()
                DispatchQueue.main.async {
                    guard let self else { return }
                    do throws(CoreError) { self.present(try self.planner.copy(source, intoItsFolderAs: n)) } catch { self.alert(message(for: error)) }
                }
            }, cancel: close)
        }
    }

    func present(_ plan: OperationPlan) {
        var sheet: NSWindow?
        let view = ReviewSheet(plan: plan, replan: { [weak self, planner] policy in
                                   do throws(CoreError) { return try planner.replan(plan, policy: policy) }
                                   catch { self?.alert(message(for: error)); return nil }   // never a silent no-op
                               },
                               confirm: { [weak self] p in self?.window?.endSheet(sheet!); self?.ops.run(p); self?.arrowLayer.hide() },
                               cancel: { [weak self] in self?.window?.endSheet(sheet!); self?.arrowLayer.hide() })
        let host = NSHostingController(rootView: view.appTint()); arrowLayer.show(arrowLayer.takePending()?.matching(plan))
        sheet = NSWindow(contentViewController: host)
        window?.beginSheet(sheet!)
    }

    @objc func copyToOther() { transfer(.copy) }
    @objc func moveToOther() { transfer(.move) }
    /// Cmd+Shift+C/M: into a browsed ZIP = insert review (M2-AC-28); out of one = extract review; else the normal copy/move review.
    func transfer(_ kind: OperationKind, _ urls: [URL]? = nil) {
        if active.remote != nil || other.remote != nil { remoteTransfer(kind, urls); return }      // download / upload review (MainWindow+SFTP.swift)
        if urls == nil, active.inBranch, active.zip == nil, other.zip == nil { reviewBranch(kind, active.targetEntries, into: other.state.folder); return }
        let urls = urls ?? active.targetEntries.map(\.url)
        if let z = other.zip { reviewInsert(urls, into: z.archive); return }
        if let z = active.zip { reviewExtract(z.archive, members: active.zipMemberTargets(), into: other.state.folder); return }
        arrowLayer.pending = arrowForTransfer(kind, urls.count); review(kind, urls, into: other.state.folder)
    }
    @objc func paste() {
        if active.remote != nil { remoteUpload(active.pasteboardURLs(), to: active); return }
        review(.copy, active.pasteboardURLs(), into: active.state.folder)
    }
    @objc func pasteMove() { if sftpBlocked() { return }; review(.move, active.pasteboardURLs(), into: active.state.folder) }
    @objc func trashTargets() {
        if active.remote != nil { remoteDelete(); return }       // no Trash on a server: permanent-delete sheet
        trash(active.targetEntries.map(\.url))
    }
    func trash(_ urls: [URL]) {
        if sftpBlocked() { return }
        do { present(try planner.trash(urls)) } catch { alert(message(for: error)) }
    }

    private func prompt(_ title: String, initial: String = "", _ done: @escaping (String) -> Void) {
        let a = NSAlert(); a.messageText = title
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24)); f.stringValue = initial
        a.accessoryView = f; a.addButton(withTitle: L("review.confirm")); a.addButton(withTitle: L("review.cancel"))
        a.beginSheetModal(for: window!) { if $0 == .alertFirstButtonReturn { done(f.stringValue) } }
    }
    private func runDirect(_ build: () throws(CoreError) -> OperationPlan) {
        do { ops.runImmediate(try build()) } catch { alert(message(for: error)) }   // the name sheet is the approval
    }
    @objc func newFolder() {
        prompt(L("prompt.newFolder")) { [self] n in makeFolder(named: n) }
    }
    func makeFolder(named n: String) {
        if active.remote != nil { remoteMkdir(n); return }
        let folder = active.state.folder
        runDirect { () throws(CoreError) in try planner.newFolder(in: folder, name: n) }
    }
    /// Rename sheet (the palette's `/rename` without argument).
    func renameSheet() {
        guard let e = active.cursorTarget else { return }
        prompt(L("prompt.rename"), initial: e.name) { [self] n in renameTo(n, e.url) }
    }
    func renameTo(_ n: String, _ url: URL? = nil) {
        if active.remote != nil { remoteRename(to: n); return }
        guard let url = url ?? active.cursorURL else { return }
        let pane = [left, right].first { $0.state.folder.standardizedFileURL == url.deletingLastPathComponent().standardizedFileURL } ?? active
        pane.pendingFocus = n   // keep the cursor on the renamed item after the reload
        runDirect { () throws(CoreError) in try planner.rename(url, to: n) }
    }
    @objc func rename() {
        if active.remote != nil { renameSheet(); return }        // no inline editing of a server name
        if active.state.targets.count >= 2, active.state.selection.count >= 2, active.zip == nil { multiRename(); return }
        if workspace.renameInline, active.cursorTarget != nil { active.beginInlineRename() } else { renameSheet() }
    }

    // MARK: folder sizes, zoom, appearance (Core: FolderSizer, ZoomLevel, WorkspaceState)

    @objc func folderSizes() { active.computeSizes() }
    /// `/sizes`: every folder in the active pane.
    func allFolderSizes() { active.computeSizes(active.state.visible.filter { $0.kind == .directory }) }

    func setZoom(_ z: ZoomLevel) {
        workspace.zoom = z; Theme.applyZoom(z)
        for p in [left, right] { p.applyZoom() }
        persist()
    }
    @objc func zoomIn() { setZoom(workspace.zoom.zoomedIn()) }
    @objc func zoomOut() { setZoom(workspace.zoom.zoomedOut()) }
    @objc func zoomReset() { setZoom(.reset) }

    func applyAppearance() {
        switch workspace.mode {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        Theme.applyAccent(workspace.accent); buttonBar.refreshAccent()
        for p in [left, right] { p.table.reloadData(); p.updateChrome(); p.updateTabBar() }; updateCommandLinePrompt()
    }

    @objc func showSettings() {
        showSheet { close in
            SettingsView(initial: workspace, usage: usage, ai: ai, exportReport: { [weak self] in self?.exportUsage() },
                         openShortcuts: { [weak self] in close(); DispatchQueue.main.async { self?.showShortcutsSettings() } },
                         openCommands: { [weak self] in close(); DispatchQueue.main.async { self?.showCommandsSettings() } },
                         openColors: { [weak self] in close(); DispatchQueue.main.async { self?.showColorRules() } }, openToolbar: { [weak self] in close(); DispatchQueue.main.async { self?.showToolbarSettings() } }, change: { [weak self] s in
                guard let self else { return }
                let zoomChanged = s.zoom != self.workspace.zoom
                self.workspace.mode = s.mode; self.workspace.accent = s.accent; self.workspace.renameInline = s.renameInline
                if s.updates.autoCheck != self.workspace.updates.autoCheck {
                    self.workspace.updates.autoCheck = s.updates.autoCheck; self.onUpdatesChanged?()
                }
                if s.network.discovery != self.workspace.network.discovery { self.workspace.network.discovery = s.network.discovery; self.applyDiscovery() }
                self.applyAppearance()
                if zoomChanged { self.setZoom(s.zoom) } else { self.persist() }
            }, close: close)
        }
    }
    @objc func clone() {
        guard let e = active.cursorTarget else { return }
        do { present(try planner.clone(e.url, as: nil)) } catch { alert(message(for: error)) }   // Copy plan: review sheet like every Copy
    }
    @objc func cancelOperation() { ops.cancel(); ai.cancel(); cancelSFTPConnect() }

    // MARK: sheets and the command palette

    private var activeSheet: NSWindow?
    /// Hosts a SwiftUI view as a sheet; the view gets a `close` closure.
    func showSheet<V: View>(_ make: (_ close: @escaping () -> Void) -> V) {
        let close: () -> Void = { [weak self] in
            if let s = self?.activeSheet { self?.window?.endSheet(s); self?.activeSheet = nil }
        }
        let s = NSWindow(contentViewController: NSHostingController(rootView: make(close).appTint()))
        activeSheet = s
        window?.beginSheet(s)
    }

    @objc func palette() {
        showSheet { close in
            PaletteView(registry: CommandRegistry(user: workspace.userCommands),
                        chords: ShortcutMap(registry: CommandRegistry(user: workspace.userCommands).commands, overrides: workspace.shortcuts), run: { [weak self] spec, arg in
                close()
                DispatchQueue.main.async { self?.run(command: spec.id, argument: arg) }   // after the sheet is gone
            }, ask: { [weak self] text in
                close()
                DispatchQueue.main.async { self?.run(command: "ask", argument: text) }
            }, close: close)
        }
    }

    /// One entry point for the palette and `/slash` commands; every case calls the same action as its menu item.
    func run(command id: String, argument arg: String, via: CommandVia = .palette) {
        usage.log(.command(id: id, via: via))
        if active.remote != nil, Self.notOnSFTPIDs.contains(id) || id.hasPrefix("user.") { sftpBlocked(); return }
        switch id {
        case "copy": copyToOther()
        case "move": moveToOther()
        case "rename": if arg.isEmpty { rename() } else { renameTo(arg) }
        case "multiRename": multiRename()
        case "sync": compareFolders()
        case "connectServer": connectToServer()
        case "volumesLeft": volumesLeft()
        case "volumesRight": volumesRight()
        case "newFolder": if arg.isEmpty { newFolder() } else { makeFolder(named: arg) }
        case "clone": clone()
        case "trash": trashTargets()
        case "refresh": refresh()
        case "hidden": toggleHidden()
        case "viewBrief": viewBrief()
        case "viewFull": viewFull()
        case "viewTree": viewTree()
        case "viewThumbnails": viewThumbnails()
        case "home": goHome()
        case "quickLook": quickLook()
        case "newTab": newTab()
        case "closeTab": closeTab()
        case "reopenTab": reopenTab()
        case "back": goBack()
        case "forward": goForward()
        case "goTo": goToFolder()
        case "undo": undoLast()
        case "operations": showOperations()
        case "jobs": showJobs()
        case "sizes": allFolderSizes()
        case "zip": zipAction()
        case "sftpDisconnect": sftpDisconnect()
        case "search": search()
        case "findInFiles": findInFiles()
        case "compareFiles": compareFiles()
        case "branchView": branchView()
        case "gitColumn": toggleGitColumn()
        case "findDuplicates": findDuplicates()
        case "splitFile": splitFile()
        case "joinFiles": joinFiles()
        case "colorSettings": showColorRules()
        case "checksum": calculateChecksum()
        case "verifyChecksum": verifyChecksum()
        case "cloudDownload": cloudDownload()
        case "cloudEvict": cloudEvict()
        case "toggleRail": toggleRail()
        case "addPlace": addPlace()
        case "zoomIn": zoomIn()
        case "zoomOut": zoomOut()
        case "zoomReset": zoomReset()
        case "togglePreview": togglePreview()
        case "edit": editFile()
        case "openVSCode": openVSCode()
        case "openTerminal": openTerminal()
        case "openClaude": openClaude()
        case "openCodex": openCodex()
        case "usageReport": exportUsage()
        case "ask": askAI(arg)
        case "aiProposal": showProposal()
        default: runRegistryExtra(id)
        }
    }

    // MARK: workspace (tabs, history, go to folder) — rules in Core

    /// Saves tabs of both panes plus the rest of the workspace (places, recent, appearance, zoom).
    func persist() {
        store.save { [weak self] in
            guard let self else { return WorkspaceState(home: FileManager.default.homeDirectoryForCurrentUser) }
            var s = self.workspace
            s.left = self.left.snapshot(); s.right = self.right.snapshot()
            return s
        }
    }
    func windowWillClose(_ n: Notification) { persist() }

    @objc func newTab() { active.newTab() }
    @objc func closeTab() { active.closeTab() }
    @objc func reopenTab() { active.reopenTab() }
    @objc func nextTab() { active.cycleTab(1) }
    @objc func prevTab() { active.cycleTab(-1) }
    @objc func goBack() { active.goBack() }
    @objc func goForward() { active.goForward() }

    /// Cmd+Shift+G: `~`, absolute and relative paths; Tab completes (Core: `PathInput`).
    @objc func goToFolder() {
        let a = NSAlert(); a.messageText = L("prompt.goTo")
        let f = GoToField(frame: NSRect(x: 0, y: 0, width: 360, height: 24)); f.stringValue = active.state.folder.path + "/"
        f.font = Theme.mono; a.accessoryView = f
        a.addButton(withTitle: L("review.confirm")); a.addButton(withTitle: L("review.cancel"))
        a.beginSheetModal(for: window!) { [self] r in
            guard r == .alertFirstButtonReturn else { return }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let url = PathInput.expand(f.stringValue, home: home, base: active.state.folder)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { active.go(to: url) }
            else { alert(message(for: .notFound(url.path))) }
        }
        a.window.initialFirstResponder = f
    }

    // MARK: ZIP (Core: ZipReader, ZipPlanner, ZipExecutor; the app runs the tool and shows the review)

    func presentZip(_ plan: ZipPlan, replan: ((ConflictPolicy) -> ZipPlan?)? = nil, replanFormat: ((ArchiveFormat) throws(CoreError) -> ZipPlan)? = nil) {
        showSheet { close in
            ZipReviewSheet(plan: plan, replan: replan, replanFormat: replanFormat,
                           confirm: { [weak self] p in close(); self?.ops.run(zip: p) }, cancel: close)
        }
    }

    func reviewInsert(_ files: [URL], into archive: URL) {
        do {
            let p = try ZipPlanner().insert(files, into: archive, policy: .skip)
            presentZip(p, replan: { try? ZipPlanner().insert(files, into: archive, policy: $0) })
        } catch { alert(message(for: error)) }
    }

    func reviewExtract(_ archive: URL, members: [String]?, into folder: URL) {
        status.stringValue = L("status.working")           // a big ISO or 7z is listed by a full scan: off the main thread, with the status line
        Task { @MainActor in
            do throws(CoreError) { presentZip(try await ArchiveTool.extractPlan(archive, members: members, into: folder)); status.stringValue = "" }
            catch { status.stringValue = ""; if error != .noOp { alert(message(for: error)) } }
        }
    }

    /// Cmd+Shift+A: in a browsed archive or with an archive under the cursor = extract to the other pane; otherwise create an archive of the targets in the other pane.
    @objc func zipAction() { zip(active.targetEntries) }
    /// Shared by ⇧⌘A and the context menu: same target, the other pane's folder.
    func zip(_ t: [Entry]) {
        if let z = active.zip { reviewExtract(z.archive, members: active.zipMemberTargets(), into: other.state.folder); return }
        if t.count == 1, ArchiveFormat.detect(t[0].url) != nil { reviewExtract(t[0].url, members: nil, into: other.state.folder); return }
        do { try compress(t) } catch { alert(message(for: error)) }
    }

    /// Archive of `t` in the other pane's folder (⇧⌘A and the context menu share this); the review sheet offers ZIP / tar.gz / tar.xz / 7z.
    func compress(_ t: [Entry]) throws(CoreError) {
        let urls = t.map(\.url), folder = other.state.folder
        presentZip(try ZipPlanner().create(urls, in: folder),
                   replanFormat: { (f: ArchiveFormat) throws(CoreError) in try ZipPlanner().create(urls, in: folder, format: f) })
    }

    /// Return on a member: extract it to a temp folder through the planner (unsafe members excluded), then open it.
    func openZipMember(_ archive: URL, _ member: String) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("krycommander-open-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            status.stringValue = L("status.working")
            Task { @MainActor in
                do throws(CoreError) {
                    let plan = try await ArchiveTool.extractPlan(archive, members: [member], into: tmp)
                    let out = await OperationsController.runTemp(plan)
                    if let e = out.error { alert(message(for: e)); return }
                    status.stringValue = L("status.done")
                    if let first = out.created.first { Launchers.open(first) }
                } catch { status.stringValue = ""; alert(message(for: error)) }
            }
        } catch let e as CoreError { alert(message(for: e)) } catch { alert(error.localizedDescription) }   // createDirectory throws untyped
    }

    // MARK: search and the Places/Recent rail (Core: FilenameSearch, Places, RecentActivity)

    let railHost = NSView()
    let railBox = BoxView()
    var railWidthConstraint: NSLayoutConstraint?
    var railView: NSHostingView<RailView>?

    /// Adds a folder (a file adds its parent) at `index`; a duplicate is refused with a status message.
    func addFavorite(_ url: URL, at index: Int? = nil) {
        let f = Places.folder(for: url)
        let added = workspace.places.add(f, at: index)
        if workspace.railVisible { refreshRail() }
        status.stringValue = L(added ? "status.placeAdded" : "status.favExists", f.lastPathComponent)
        if added { persist() }
    }
    @objc func addPlace() { addFavorite(active.state.folder) }

    /// Ctrl+1...9 (menu item tag = n).
    @objc func jumpFavorite(_ sender: NSMenuItem) {
        let favs = VolumeList.places(workspace.places.items, hidingNetworkIn: volumeFacts)   // the order the rail shows
        guard (1...9).contains(sender.tag), favs.indices.contains(sender.tag - 1) else { return }
        let p = favs[sender.tag - 1]
        active.go(to: p.url); active.focus()
    }

    func openFavoriteInNewTab(_ url: URL) { active.newTab(); active.go(to: url); active.focus() }

    // search() and findInFiles() live in MainWindow+Search.swift

    // MARK: reviewed undo (Core: Journal, UndoPlanner)

    /// Cmd+Z: not while a text field has the keyboard (the field's own undo wins).
    @objc func undoLast() {
        if window?.firstResponder is NSTextView { window?.firstResponder?.tryToPerform(Selector(("undo:")), with: nil); return }
        guard let j = journal else { return }
        Task { @MainActor in
            let all = await j.records()
            guard let rec = UndoPlanner().latestUndoable(in: all) else { status.stringValue = L("undo.nothing"); return }
            reviewUndo(rec, all)
        }
    }

    private func reviewUndo(_ rec: OperationRecord, _ all: [OperationRecord]) {
        do {
            let plan = try UndoPlanner().plan(undo: rec, all: all)
            showSheet { close in
                UndoSheet(plan: plan, confirm: { [weak self] in close(); self?.ops.run(undo: plan) }, cancel: close)
            }
        } catch { alert(message(for: error)) }
    }

    @objc func showOperations() {
        guard let j = journal else { return }
        Task { @MainActor [weak self] in
            let all = await j.records()
            self?.showSheet { close in
                OperationsListSheet(records: all, canUndo: { UndoPlanner().canUndo($0, in: all) },
                                    undo: { [weak self] r in close(); DispatchQueue.main.async { self?.reviewUndo(r, all) } },
                                    undoBatch: { [weak self] b in close(); DispatchQueue.main.async { self?.reviewUndoBatch(b, all) } },
                                    close: close)
            }
        }
    }

    // MARK: view / go

    @objc func quickLook() { ql.toggle() }
    @objc func open() { active.activateCursor() }
    @objc func openWith() { active.openWithMenu() }
    @objc func enterPackage() { active.enterAsFolder() }
    @objc func parent() { active.goParent() }
    @objc func copyPB() { active.copyToPasteboard() }
    @objc func copyPath() { active.copyPathToPasteboard() }
    @objc func selectAll() { active.state.selectAll(); active.refreshView() }
    @objc func deselectAll() { active.state.deselectAll(); active.refreshView() }
    @objc func sortName() { active.sort(.name) }
    @objc func sortDate() { active.sort(.date) }
    @objc func sortSize() { active.sort(.size) }
    /// View menu, header segmented control and palette: the active pane's tab.
    @objc func viewBrief() { active.setMode(.brief) }
    @objc func viewFull() { active.setMode(.full) }
    @objc func viewTree() { active.setMode(.tree) }
    @objc func viewThumbnails() { active.setMode(.thumbnails) }
    func setThumbnailSize(_ v: Int) {
        workspace.thumbnailSize = ThumbnailSize.clamp(v)
        for p in [left, right] { p.thumbSlider.integerValue = workspace.thumbnailSize; p.canvas?.stamp = nil; p.renderMode() }
        persist()
    }
    @objc func toggleHidden() { showHidden.toggle(); for p in [left, right] { p.showHidden = showHidden; p.reload() } }
    @objc func refresh() { active.reload() }
    @objc func goHome() { active.go(to: FileManager.default.homeDirectoryForCurrentUser) }
    @objc func goDesktop() { active.go(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")) }
    @objc func goDownloads() { active.go(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")) }
    @objc func focusFilter() { active.focusFilter() }

    /// Window-wide action bar: every button runs the same @objc action as the menu item; the shortcut is shown under it.
    private static func actionBar(target: MainWindowController) -> NSView {
        let items: [(String, String, Selector)] = [
            ("act.copy", "⇧⌘C", #selector(copyToOther)), ("act.move", "⇧⌘M", #selector(moveToOther)),
            ("act.trash", "⌘⌫", #selector(trashTargets)), ("act.rename", "⇧⌘R", #selector(rename)),
            ("act.newFolder", "⇧⌘N", #selector(newFolder)), ("act.clone", "⌘D", #selector(clone)),
            ("act.refresh", "⌘R", #selector(refresh)), ("act.quickLook", "⌘Y", #selector(quickLook as (MainWindowController) -> () -> Void)),
            ("act.openWith", "⇧↩", #selector(openWith)), ("act.palette", "⇧⌘P", #selector(palette))]
        let row = NSStackView(views: items.map { key, hint, sel in
            let b = ActionButton(title: L(key), target: target, action: sel)
            b.hint = hint
            b.isBordered = false; b.bezelStyle = .regularSquare; b.focusRingType = .none
            b.refusesFirstResponder = true   // keys stay in the pane
            b.translatesAutoresizingMaskIntoConstraints = false; b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            return b
        })
        row.distribution = .fillEqually; row.spacing = 8; row.translatesAutoresizingMaskIntoConstraints = false
        let box = BoxView(); box.fill = Theme.appBg; box.edges = [.top]; box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10)])
        return box
    }

    /// Free space of the active pane's volume (right side of the status bar).
    private func updateFreeSpace() {
        guard active.remote == nil else { freeSpace.stringValue = ""; return }   // no local volume behind a server folder
        let v = try? active.state.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeSpace.stringValue = v?.volumeAvailableCapacityForImportantUsage.map { L("status.free", formatBytes($0)) } ?? ""
    }
}

/// The content runs under the transparent title bar, so outside the title text a click lands in the content view.
/// This band over the top 28 pt behaves like a real title bar: drag moves the window, double-click follows
/// System Settings > Desktop & Dock > "Double-click a window's title bar to" (zoom, minimise or nothing).
@MainActor final class TitleBarBand: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard let w = window else { return }
        if event.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "Minimize": w.performMiniaturize(nil)
            case "None": break
            default: w.performZoom(nil)
            }
        } else {
            w.performDrag(with: event)
        }
    }
}
