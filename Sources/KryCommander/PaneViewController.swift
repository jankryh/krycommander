import AppKit
import KryCommanderCore

/// NSTableView that forwards keys to the pane (all decisions are in Core's PaneState).
final class PaneTableView: NSTableView {
    weak var pane: PaneViewController?
    override var acceptsFirstResponder: Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? {
        pane?.contextMenu(forRow: row(at: convert(event.locationInWindow, from: nil)))
    }
    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if pane?.handleMouseDown(event, row: row) == true { if event.modifierFlags.contains(.shift) { super.mouseDown(with: event) }; return }   // Shift-drag still drags
        super.mouseDown(with: event)
        if row >= 0, pane?.zip == nil, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty { pane?.state.click(row: row) }
    }
    override func rightMouseDown(with e: NSEvent) {
        let r = row(at: convert(e.locationInWindow, from: nil))
        if r < 0 || pane?.zip != nil || !RightDrag.track(e, in: self, urls: { pane?.dragURLs(index: r) ?? [] }, frame: rect(ofRow: r)) { super.rightMouseDown(with: e) }
    }
    override func keyDown(with event: NSEvent) {
        if pane?.handleKey(event) != true { pane?.reportUnhandled(event); super.keyDown(with: event) }
    }
    override func becomeFirstResponder() -> Bool { pane?.setActive(true); return super.becomeFirstResponder() }
    /// Mouse buttons 4/5 = back/forward (M2-AC-02).
    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber { case 3: pane?.goBack(); case 4: pane?.goForward(); default: super.otherMouseDown(with: event) }
    }
}

@MainActor final class PaneViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var state: PaneState
    var showHidden = false
    var onActivate: ((PaneViewController) -> Void)?
    var onSwitchPane: (() -> Void)?
    var onVolumes: ((PaneViewController, NSView) -> Void)?   // drive popup (V13-AC-60)
    let volumeButton = NSButton(title: "", target: nil, action: nil)
    var onCursorChange: (() -> Void)?
    var onDrop: (([URL], OperationKind) -> Void)?   // sources, kind -> review sheet
    var onError: ((CoreError) -> Void)?
    var isActive = false { didSet { updateChrome(); if isActive != oldValue { updateTabBar() } } }

    let table = PaneTableView()
    let scroll = NSScrollView()
    var canvas: ItemCanvas?
    var tree: TreeState?
    var treeGen = 0, treePending: Set<String> = []     // listings in flight; the generation drops answers from before a refresh
    let modeControl = NSSegmentedControl(labels: ["", "", "", ""], trackingMode: .selectOne, target: nil, action: nil)
    let thumbSlider = NSSlider(value: Double(ThumbnailSize.default), minValue: Double(ThumbnailSize.range.lowerBound), maxValue: Double(ThumbnailSize.range.upperBound), target: nil, action: nil)
    private let pathLabel = CrumbBar()   // clickable mono breadcrumbs: each component navigates the pane
    private let filterField = NSTextField()
    private let titleLabel = themedLabel(font: Theme.monoBold)
    private let accentBar = BoxView(), header = BoxView(), footer = BoxView(), filterBox = BoxView()
    let footerLabel = themedLabel(color: Theme.secondary), tagLabel = themedLabel(font: Theme.monoBold)
    let isLeft: Bool
    let watcher = DirectoryWatcher()
    let lister = DirectoryLister()
    /// Branch view state (PaneViewController+Branch.swift): the folder it was switched on in, the listing task and its cancel flag.
    var cloudStates: [URL: CloudState] = [:], cloudTask: Task<Void, Never>?   // iCloud rows only (V14 item 9)
    var gitStates: [String: GitFileState] = [:], gitLabel: String?, gitGeneration = 0   // Git column (V15 item 2, GitBadges.swift)
    let gitWatcher = DirectoryWatcher()
    var branchRoot: URL?, branchTask: Task<Void, Never>?, branchCancel: BranchCancel?, branchNote = ""

    private static let dragType = NSPasteboard.PasteboardType("dev.kryhut.krycommander.pane")

    init(tabs: PaneTabs, isLeft: Bool) {
        self.isLeft = isLeft
        self.tabs = tabs
        state = PaneState(folder: tabs.current.folder, sort: tabs.current.sort)
        state.filter = tabs.current.filter
        super.init(nibName: nil, bundle: nil); sync.reset(sort: tabs.current.sort)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: tabs and history (all rules in Core: PaneTabs, NavigationHistory)

    var tabs: PaneTabs   // TabBar.swift mutates it via the extension in another file
    var onUnhandledKey: ((String) -> Void)?   // modifier chords nothing handled (usage log)
    var onNavigate: ((URL) -> Void)?       // every folder entered (Recent)
    var onTabsChanged: (() -> Void)?       // persistence
    var onRename: ((String, URL) -> Void)? // inline rename confirmed: new name, item
    var onStatus: ((String) -> Void)?
    // folder sizes (PaneFeatures.swift)
    let sizer = FolderSizer()
    var sizeTask: Task<Void, Never>?
    var sizing: Set<String> = [], partialSizes: Set<String> = []
    var renameEditing: Entry?
    /// Name to put the cursor on at the next reload that contains it (after a rename).
    var pendingFocus: String?
    // ZIP browsing (ZipPane.swift)
    var zip: ZipView?
    var remote: RemoteView?                              // a server folder shown as a virtual folder (SFTPPane.swift)
    var promiseDelegates: [ZipPromiseDelegate] = []
    var onZipOpen: ((URL, String) -> Void)?              // archive, member: extract to temp and open
    var onZipDrop: (([URL], URL) -> Void)?               // files dropped onto a browsed ZIP -> insert review
    var onOpenFile: ((URL) -> Void)?                     // Recent files
    weak var host: MainWindowController?                 // context menus act through the window controller (ContextMenus.swift)
    var sync = ListingSync(sort: SortSpec(key: .name))
    func syncTableCursorPublic() { syncTableCursor() }
    private let tabBar = BoxView(), tabStack = NSStackView()
    private var tabBarHeight: NSLayoutConstraint?

    /// Copy the live sort/filter back into the tab before leaving it.
    func syncTab() { tabs.current.sort = sync.want; tabs.current.filter = state.filter }

    func loadTab() {
        leaveRemote()      // a tab never keeps a server view: SFTP tabs are not restored (ADR 0009)
        state = PaneState(folder: tabs.current.folder, sort: tabs.current.sort); sync.reset(sort: tabs.current.sort)
        state.filter = tabs.current.filter
        canvas?.stamp = nil      // a new state restarts `revision` at the same value for any folder: never reuse the old tab's items
        tree = nil; applyColumns(); applyMode(); reload(); updateTabBar(); onTabsChanged?()
    }
    func newTab() { syncTab(); tabs.open(); loadTab() }
    func closeTab() { syncTab(); if tabs.close() { loadTab() } }
    func cycleTab(_ delta: Int) { syncTab(); tabs.cycle(delta); loadTab() }
    func goBack() { if let u = tabs.current.history.back() { go(to: u, record: false) } }
    func goForward() { if let u = tabs.current.history.forward() { go(to: u, record: false) } }
    /// Snapshot for persistence.
    func snapshot() -> PaneTabs { syncTab(); return tabs }

    func updateTabBar() {
        tabStack.arrangedSubviews.forEach { tabStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        tabBarHeight?.constant = 24          // always visible, also with one tab
        let labels = tabs.labels
        for i in tabs.tabs.indices {
            let v = TabItemView(label: labels[i], active: i == tabs.active, canClose: tabs.tabs.count > 1, paneActive: isActive)
            v.onSelect = { [weak self] in self?.selectTab(i) }
            v.onClose = { [weak self] in self?.closeTab(at: i) }
            v.onCloseOthers = { [weak self] in self?.closeOtherTabs(keeping: i) }
            v.onDuplicate = { [weak self] in self?.duplicateTab(at: i) }
            tabStack.addArrangedSubview(v)
        }
        let plus = NSButton(title: "", target: self, action: #selector(plusClicked))
        plus.isBordered = false; plus.focusRingType = .none; plus.refusesFirstResponder = true
        plus.attributedTitle = NSAttributedString(string: " + ", attributes: [.font: Theme.monoBold, .foregroundColor: Theme.secondary])
        tabStack.addArrangedSubview(plus)
    }
    @objc private func plusClicked() { newTab(); focus() }
    private func selectTab(_ i: Int) { syncTab(); tabs.select(i); loadTab(); focus() }

    /// Keep every column inside the pane: Name gives back whatever the others take (saved widths can exceed the pane).
    override func viewDidLayout() {
        super.viewDidLayout()
        guard let name = table.tableColumn(withIdentifier: .init("name")), let clip = table.enclosingScrollView?.contentView else { return }
        let others = table.tableColumns.filter { $0 !== name }.reduce(0) { $0 + $1.width }
        let w = max(name.minWidth, clip.bounds.width - others)
        if abs(name.width - w) > 0.5 { name.width = w }
    }

    override func loadView() {
        // Fixed columns are measured from the mono font (+12 pt cell padding); only Name flexes.
        func fit(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: Theme.mono]).width) + 12 }
        let dateW = Self.dateColumnWidth()   // cs "24.12.2026 23:59"
        for (id, key, w, mn) in [("glyph", "", fit("[/]"), fit("[/]")), ("name", "col.name", 260.0, 80.0),
                                 ("size", "col.size", Theme.columnWidth(9), fit("0 B")), ("date", "col.date", dateW, dateW)] {   // date never narrower than a full date: no truncated years
            let c = NSTableColumn(identifier: .init(id)); c.width = w; c.minWidth = mn
            let h = ThemedHeaderCell(); h.set(title: key.isEmpty ? "" : L(key), right: id == "size" || id == "date")
            c.headerCell = h
            c.resizingMask = id == "glyph" ? [] : [.autoresizingMask, .userResizingMask]
            table.addTableColumn(c)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle   // Name absorbs window resizes and gives way when another column is dragged wider
        table.autosaveName = isLeft ? "pane.left.columns" : "pane.right.columns"; table.autosaveTableColumns = true   // user widths survive restarts
        table.pane = self
        table.dataSource = self; table.delegate = self
        table.allowsMultipleSelection = false      // selection lives in PaneState (marks), not in the table
        table.usesAlternatingRowBackgroundColors = false; table.style = .plain   // ThemedRowView draws the stripes, none below the last row
        table.backgroundColor = Theme.paneBg; table.gridStyleMask = []   // column lines are drawn per row (ThemedRowView), so they stop at the last row; table.rowHeight = Theme.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0); table.focusRingType = .none
        table.headerView?.frame.size.height = Theme.rowHeight
        applyColumns()
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        table.target = self; table.doubleAction = #selector(activateCursor)
        table.action = #selector(rowClicked)
        scroll.documentView = table; scroll.hasVerticalScroller = true
        scroll.drawsBackground = true; scroll.backgroundColor = Theme.paneBg
        scroll.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.onPick = { [weak self] url in self?.pathClicked(url) }
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        filterField.placeholderString = L("filter.placeholder"); filterField.font = Theme.mono
        filterField.textColor = Theme.text; filterField.drawsBackground = true; filterField.backgroundColor = Theme.paneBg
        filterField.isBordered = false; filterField.drawsBackground = false; filterField.focusRingType = .none
        filterField.delegate = self; filterField.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = L(isLeft ? "pane.left" : "pane.right")
        accentBar.fill = Theme.accent; accentBar.translatesAutoresizingMaskIntoConstraints = false
        header.fill = Theme.headerBg; header.edges = [.bottom]; header.translatesAutoresizingMaskIntoConstraints = false
        footer.fill = Theme.headerBg; footer.edges = [.top]; footer.translatesAutoresizingMaskIntoConstraints = false
        filterBox.fill = Theme.paneBg; filterBox.edges = [.top, .bottom, .left, .right]; filterBox.line = Theme.controlBorder
        filterBox.translatesAutoresizingMaskIntoConstraints = false; filterBox.addSubview(filterField); filterBox.searchStyle()
        volumeButton.image = NSImage(systemSymbolName: "externaldrive", accessibilityDescription: L("volumes.button"))
        volumeButton.isBordered = false; volumeButton.toolTip = L("volumes.button"); volumeButton.setAccessibilityLabel(L("volumes.button"))
        volumeButton.refusesFirstResponder = true; volumeButton.target = self; volumeButton.action = #selector(showVolumes)
        volumeButton.translatesAutoresizingMaskIntoConstraints = false
        for (i, sym) in ["list.bullet", "tablecells", "list.bullet.indent", "square.grid.2x2"].enumerated() {
            modeControl.setImage(NSImage(systemSymbolName: sym, accessibilityDescription: L(["menu.viewBrief", "menu.viewFull", "menu.viewTree", "menu.viewThumbnails"][i])), forSegment: i)
            modeControl.setToolTip(L(["menu.viewBrief", "menu.viewFull", "menu.viewTree", "menu.viewThumbnails"][i]), forSegment: i)
        }
        modeControl.controlSize = .small; modeControl.segmentStyle = .smallSquare; modeControl.refusesFirstResponder = true
        modeControl.target = self; modeControl.action = #selector(modeChanged); modeControl.translatesAutoresizingMaskIntoConstraints = false
        thumbSlider.controlSize = .small; thumbSlider.isContinuous = false; thumbSlider.refusesFirstResponder = true; thumbSlider.toolTip = L("view.thumbnailSize")
        thumbSlider.target = self; thumbSlider.action = #selector(thumbSizeChanged); thumbSlider.isHidden = true
        thumbSlider.translatesAutoresizingMaskIntoConstraints = false
        for v in [accentBar, titleLabel, volumeButton, modeControl, thumbSlider, pathLabel, filterBox] { header.addSubview(v) }
        for v in [footerLabel, tagLabel] { footer.addSubview(v) }
        let root = BoxView(); root.fill = Theme.paneBg
        tabBar.fill = Theme.headerBg; tabBar.edges = [.bottom]; tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabStack.spacing = 2; tabStack.translatesAutoresizingMaskIntoConstraints = false; tabBar.addSubview(tabStack)
        tabBar.clipsToBounds = true
        for v in [header, scroll, footer] { root.addSubview(v) }
        header.addSubview(tabBar)
        let tbh = tabBar.heightAnchor.constraint(equalToConstant: 0); tabBarHeight = tbh
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2), tbh,
            tabBar.leadingAnchor.constraint(equalTo: header.leadingAnchor), tabBar.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            tabStack.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor, constant: 6), tabStack.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor), header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            accentBar.leadingAnchor.constraint(equalTo: header.leadingAnchor), accentBar.topAnchor.constraint(equalTo: header.topAnchor),
            accentBar.trailingAnchor.constraint(equalTo: header.trailingAnchor), accentBar.heightAnchor.constraint(equalToConstant: 2),
            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            volumeButton.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8), volumeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleLabel.topAnchor.constraint(equalTo: header.topAnchor, constant: 6),
            modeControl.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -8), modeControl.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            thumbSlider.trailingAnchor.constraint(equalTo: modeControl.leadingAnchor, constant: -8), thumbSlider.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            thumbSlider.widthAnchor.constraint(equalToConstant: 90),
            pathLabel.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 4),
            pathLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            pathLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -8),
            filterBox.topAnchor.constraint(equalTo: pathLabel.bottomAnchor, constant: 4),
            filterBox.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            filterBox.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -8),
            filterBox.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
            filterBox.heightAnchor.constraint(equalToConstant: 24),
            filterField.leadingAnchor.constraint(equalTo: filterBox.leadingAnchor, constant: 24),
            filterField.trailingAnchor.constraint(equalTo: filterBox.trailingAnchor, constant: -6),
            filterField.centerYAnchor.constraint(equalTo: filterBox.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor), footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor), footer.heightAnchor.constraint(equalToConstant: 24),
            footerLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 10),
            footerLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            tagLabel.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            tagLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footerLabel.trailingAnchor.constraint(lessThanOrEqualTo: tagLabel.leadingAnchor, constant: -8),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
        ])
        view = root
        updateChrome(); updateTabBar(); applyMode()
    }

    var window: NSWindow? { view.window }
    func focus() { view.window?.makeFirstResponder(canvas ?? table) }
    @objc func showVolumes() { onVolumes?(self, volumeButton) }
    func setActive(_ a: Bool) { if a { onActivate?(self) } }

    // MARK: loading (off the main thread; generation guards stale results)

    func reload(focus name: String? = nil) {
        if remote != nil { reloadRemote(focus: name); return }
        if zip != nil { reloadZip(); return }
        if inBranch { reloadBranch(); return }
        let t = sync.loadStarted(), folder = state.folder, hidden = showHidden, lister = lister, prep = prepareInput
        Task { [weak self] in
            let result = await Task.detached { () -> Result<PreparedListing, CoreError> in   // list and sort off the main thread (V16-AC-18)
                do throws(CoreError) { return .success(prep.prepare(try lister.list(folder, showHidden: hidden))) } catch { return .failure(error) }
            }.value
            guard let self, self.sync.isLatest(t) else { return }
            switch result {
            case .success(let listed):
                guard await self.settle(listed, t) else { return }
                if let name = name ?? self.pendingFocus { self.state.focus(name) }
                if self.pendingFocus.map({ n in self.state.unfilteredEntries.contains { $0.name == n } }) == true { self.pendingFocus = nil }
                self.treeGen += 1; self.treePending = []; self.tree?.refresh()
                self.refreshCloud()
                self.refreshGit()
                self.table.reloadData(); self.syncTableCursor(); self.updateChrome(); self.renderMode()
            case .failure(let e): self.onError?(e)
            }
            self.watcher.watch(self.state.folder) { [weak self] in self?.folderChanged() }
        }
    }

    func go(to folder: URL, focus name: String? = nil, record: Bool = true) {
        leaveRemote()
        zip = nil
        if inBranch { endBranch() }
        sizeTask?.cancel(); sizing = []; partialSizes = []      // navigating away cancels the computation (M2-AC-23)
        if record { tabs.current.history.visit(folder.standardizedFileURL) }
        state.enter(folder); table.reloadData(); reload(focus: name)
        updateTabBar(); onNavigate?(folder); onTabsChanged?()
    }

    func refreshView() { table.reloadData(); syncTableCursor(); updateChrome(); renderMode(); onCursorChange?() }

    private func syncTableCursor() {
        if let c = state.cursor { table.selectRowIndexes([c], byExtendingSelection: false); table.scrollRowToVisible(c) }
        else { table.deselectAll(nil) }
    }

    func updateChrome() {
        pathLabel.show(remote.map { URL(fileURLWithPath: $0.path.path, isDirectory: true) } ?? state.folder)   // crumbs of the server path; a click maps back to RemotePath
        if filterField.stringValue != state.filter { filterField.stringValue = state.filter }
        accentBar.isHidden = !isActive; accentBar.fill = Theme.accent   // re-read: the accent can change in Settings
        titleLabel.textColor = isActive ? Theme.accent : Theme.muted
        modeControl.selectedSegmentBezelColor = isActive ? Theme.accent : Theme.muted   // accent only in the focused pane
        // The volume the folder lives on, named, with a chevron so it reads as a popup.
        volumeButton.title = " " + (remote?.server.display ?? VolumeList.containing(state.folder, in: host?.volumeFacts ?? [])?.name ?? L("volumes.button"))
        volumeButton.imagePosition = .imageLeading
        volumeButton.image = NSImage(systemSymbolName: remote == nil ? "externaldrive" : "lock.fill", accessibilityDescription: L("volumes.button"))
        volumeButton.attributedTitle = NSAttributedString(string: volumeButton.title + " ▾", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.muted])
        footerLabel.stringValue = L("pane.footer", isTree ? tree?.visibleCount ?? 0 : state.visibleCount, state.selection.count, formatBytes(state.selectionBytes))
        if inBranch { footerLabel.stringValue += branchNote }
        if let e = state.cursorEntry, let s = cloudStates[e.url], let l = Cloud.label(s) { footerLabel.stringValue += " · " + l }
        if let g = gitLabel { footerLabel.stringValue += " · " + g }
        tagLabel.stringValue = L(isActive ? "pane.tag.focused" : "pane.tag.ready")   // inactive pane: muted READY (symmetry)
        tagLabel.textColor = isActive ? Theme.accent : Theme.muted
        for c in table.tableColumns {
            let key = SortKey(rawValue: c.identifier.rawValue)
            // Indicator sits right after the title (`Name ▲`), drawn as part of the header text.
            let arrow = key != nil && key == state.sort.key ? (state.sort.ascending ? " ▲" : " ▼") : ""
            let id = c.identifier.rawValue
            (c.headerCell as? ThemedHeaderCell)?.set(title: id == "glyph" ? "" : L("col." + id) + arrow, right: id == "size" || id == "date")
        }
        table.headerView?.needsDisplay = true
        table.enumerateAvailableRowViews { v, _ in (v as? ThemedRowView)?.paneActive = self.isActive }
    }

    func focusFilter() { view.window?.makeFirstResponder(filterField) }
    func controlTextDidBeginEditing(_ n: Notification) { setActive(true) }
    func controlTextDidChange(_ n: Notification) { state.filter = filterField.stringValue; refreshView() }
    /// Return / Escape / Down in the filter field hand the keyboard back to the list.
    func controlTextDidEndEditing(_ n: Notification) {
        if let tf = n.object as? NSTextField, tf !== filterField { renameDidEndEditing(tf) }
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if let tf = c as? NSTextField, tf !== filterField { return renameCommand(tf, sel) }
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)): state.filter = ""; refreshView(); focus(); return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)): focus(); return true
        default: return false
        }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { state.visible.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = ThemedRowView(); v.index = row; v.paneActive = isActive
        v.marked = state.selection.contains(state.visible[row].id)
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let e = state.visible[row], id = col?.identifier.rawValue ?? ""
        let cell = NSTableCellView(); let text = themedLabel(font: Theme.paneFont)
        text.lineBreakMode = .byTruncatingMiddle
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(text); cell.textField = text
        NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                                     text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                                     text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        let isUp = e.name == PaneState.parentRowName, marked = state.selection.contains(e.id)
        switch id {
        case "glyph":
            // Brackets muted, the type char in secondary (files) or accent (folders, links).
            let inner = Display.glyph(e).dropFirst().dropLast()
            let s = NSMutableAttributedString(string: "[", attributes: [.font: Theme.paneFont, .foregroundColor: Theme.muted])
            s.append(NSAttributedString(string: String(inner), attributes: [.font: Theme.paneFont, .foregroundColor: e.kind == .file ? Theme.secondary : Theme.accent]))
            s.append(NSAttributedString(string: "]", attributes: [.font: Theme.paneFont, .foregroundColor: Theme.muted]))
            if !isUp, remote == nil { s.append(TagStore.dots(for: e.url, font: Theme.paneFont)) }
            text.attributedStringValue = s
        case "git": gitCell(e, text)
        case "path": text.stringValue = isUp ? "" : e.relativeDir; text.textColor = Theme.secondary
        case "ext", "kind", "permissions", "owner", "created":
            text.stringValue = isUp ? "" : extraText(id, e); text.textColor = Theme.secondary
            if id == "permissions" { text.font = Theme.mono }
        case "date":
            text.stringValue = isUp ? "" : formatDate(e.modified); text.alignment = .right; text.textColor = Theme.secondary
        case "size":
            text.stringValue = isUp ? "" : sizeText(e); text.alignment = .right; text.textColor = Theme.secondary
        default:
            let color = marked ? Theme.accent : Theme.ruleColor(host?.workspace.colorRules.match(name: e.name, isDirectory: e.kind == .directory)) ?? Theme.text   // cursor/selection > marked > colour rule
            let s = NSMutableAttributedString(string: e.name, attributes: [.font: Theme.paneFont, .foregroundColor: color])
            if !isUp { Cloud.appendSymbol(cloudStates[e.url] ?? .local, to: s) }
            if e.kind == .symlink {
                let target = remote != nil ? "" : (try? FileManager.default.destinationOfSymbolicLink(atPath: e.url.path)) ?? "?"   // a server link's target is not read
                s.append(NSAttributedString(string: " → " + target, attributes: [.font: Theme.paneFont, .foregroundColor: Theme.muted]))
            }
            if !isUp, remote == nil { s.append(TagStore.dots(for: e.url, font: Theme.paneFont)) }
            text.attributedStringValue = s
            text.lineBreakMode = .byTruncatingMiddle   // attributed value resets it; keep long names on one line
            text.toolTip = e.name
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { true }
    func tableViewSelectionDidChange(_ n: Notification) {
        let r = table.selectedRow
        if r >= 0, r < state.visible.count, state.cursor != r { state.focus(state.visible[r].id); onCursorChange?() }
    }
    // The table draws the column lines, so redraw them while a column is dragged wider or narrower.
    func tableViewColumnDidResize(_ notification: Notification) {
        table.needsDisplay = true
        // Another column was dragged: let Name absorb it so the table stays inside the pane.
        if (notification.userInfo?["NSTableColumn"] as? NSTableColumn)?.identifier.rawValue != "name" { view.needsLayout = true }
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        if let k = SortKey(rawValue: tableColumn.identifier.rawValue) { sort(k) }
    }

    // MARK: keys

    @objc func activateCursor() {
        if remote != nil { remoteActivate(); return }
        if zip != nil { zipActivate(); return }
        if isTree { enterTreeCursor(); return }
        if state.isOnParentRow { goParent(); return }
        guard let e = state.cursorEntry else { return }
        if let dir = DirectoryLister.folderTarget(of: e) { go(to: dir) }   // folders and symlinks to folders
        else if ArchiveFormat.detect(e.url) != nil { enterZip(e.url) }       // ZIP, 7z, rar, iso, tar family, cpio, xar: browse like a folder (M2-AC-18, V13-AC-26)
        else { onOpenFile?(e.url); Launchers.open(e.url) }
    }

    func enterAsFolder() {
        if remote != nil { remoteActivate(); return }
        if zip != nil { zipActivate(); return }
        if state.isOnParentRow { goParent() }
        else if let e = state.cursorEntry, e.kind == .directory || DirectoryLister.folderTarget(of: e) != nil { go(to: e.url) }
    }

    func goParent() {
        if remote != nil { remoteUp(); return }
        if zip != nil { zipUp(); return }
        if let p = state.parent() { go(to: p.folder, focus: p.focus) }
    }

    private func pathClicked(_ url: URL) {
        if remote != nil { if let p = try? RemotePath(url.path) { remoteGo(p) }; focus(); return }
        guard url.standardizedFileURL != state.folder.standardizedFileURL else { return }
        let child = state.folder.standardizedFileURL.pathComponents.dropFirst(url.standardizedFileURL.pathComponents.count).first
        go(to: url, focus: child); focus()
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let shift = mods == .shift
        if let handled = modeKey(event, mods) { if handled { refreshView() }; return handled }
        switch event.keyCode {
        case 48 where mods.isEmpty || shift:                    // Tab / Shift+Tab: switch pane (Ctrl+Tab is the tab menu item)
            onSwitchPane?(); return true
        case 126 where mods.isEmpty || mods == .option: state.move(.up)
        case 125 where mods.isEmpty || mods == .option: state.move(.down)
        case 126 where shift: state.extend(.up)
        case 125 where shift: state.extend(.down)
        case 116: state.move(.pageUp(pageSize))
        case 121: state.move(.pageDown(pageSize))
        case 115: state.move(.home)
        case 119: state.move(.end)
        case 99 where mods.isEmpty: if host?.sftpBlocked() != true { host?.togglePreview() }; return true        // F3 viewer, fixed key (ADR 0011)
        case 118 where mods.isEmpty: if host?.sftpBlocked() != true { host?.editFile() }; return true             // F4 editor
        case 36, 76:                                            // Return
            if shift { openWithMenu() } else if mods.isEmpty { activateCursor() } else { return false }
            return true
        case 49 where mods.isEmpty && state.filter.isEmpty: state.toggleMark(advance: true)
        case 51 where mods.isEmpty:                             // Backspace
            if state.filter.isEmpty { goParent(); return true }
            state.filter.removeLast()
        case 53:                                                // Escape: sizes, filter, then selection
            if !sizing.isEmpty { cancelSizes(); return true }
            if inBranch, branchTask != nil { branchCancel?.cancel(); return true }
            if !state.filter.isEmpty { state.filter = "" } else if state.selection.isEmpty, inBranch { toggleBranch(); return true } else { state.deselectAll() }
        default:
            // Empty filter: + / - open the pattern field, * inverts (a filter that starts with those is typed via ⌘F).
            if state.filter.isEmpty, mods.isEmpty || shift, let ch = event.characters, ch == "+" || ch == "-" || ch == "*" {
                if ch != "*" { selectByPattern(select: ch == "+"); return true }
                state.invertMarks(); break
            }
            guard mods.isEmpty || shift, let c = event.characters, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }),
                  !c.isEmpty, event.keyCode != 49 || !state.filter.isEmpty else { return false }
            state.filter += c
        }
        refreshView(); return true
    }

    var pageSize: Int { max(1, Int(table.visibleRect.height / max(table.rowHeight + 2, 1)) - 1) }

    func openWithMenu() {
        guard remote == nil, let c = state.cursor, let url = state.cursorEntry?.url else { return }
        let menu = Launchers.openWithMenu(for: url, target: self, action: #selector(openWithPicked(_:)))
        menu.popUp(positioning: nil, at: NSPoint(x: 20, y: table.rect(ofRow: c).maxY), in: table)
    }
    @objc func openWithPicked(_ item: NSMenuItem) {
        if let a = item.representedObject as? [URL], a.count == 2 { Launchers.open(a[0], with: a[1]) }
    }

    // MARK: drag & drop (rules in Core: DropRules)

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        if remote != nil { return nil }                     // nothing is dragged out of a server pane (copy with ⇧⌘C)
        if zip != nil { return zipPromise(for: row) }       // members are delivered as file promises (M2-AC-28)
        guard row < state.visible.count, state.visible[row].name != PaneState.parentRowName else { return nil }
        // The marked set is written in draggingSession(willBeginAt:); this just lets the drag start on a row.
        return state.visible[row].url as NSURL
    }

    /// AC-05 rule: dragging a marked row drags every marked entry, otherwise only that row.
    func tableView(_ tableView: NSTableView, draggingSession s: NSDraggingSession, willBeginAt p: NSPoint,
                   forRowIndexes rows: IndexSet) {
        guard zip == nil, let r = rows.first, r < state.visible.count, state.selection.contains(state.visible[r].id) else { return }
        s.draggingPasteboard.clearContents()
        s.draggingPasteboard.writeObjects(state.targets.map { $0.url as NSURL })
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        tableView.setDropRow(-1, dropOperation: .on); host?.dragOver(self, info)
        return info.draggingSourceOperationMask.contains(.copy) || info.draggingSourceOperationMask.contains(.move) ? .copy : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation op: NSTableView.DropOperation) -> Bool {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                             options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
        else { return false }
        if remote != nil { host?.remoteUpload(urls, to: self); return true }   // local files dropped on a server = upload review
        if let z = zip { if DropRules.acceptsDrop(ontoArchive: z.archive) { onZipDrop?(urls, z.archive) }; return true }   // ZIP = insert review; other archives are read-only
        return acceptDropped(urls, fromPane: (info.draggingSource as? NSTableView) is PaneTableView)
    }

    /// Shared by the table and the canvases: same rules (DropRules), always ends in the review sheet.
    func acceptDropped(_ urls: [URL], fromPane: Bool) -> Bool {
        let flags = NSEvent.modifierFlags
        let vols = DeviceVolumeResolver(); host?.dragEnded()
        let same = (try? vols.volume(of: urls[0])) == (try? vols.volume(of: state.folder))
        let kind = DropRules.operation(from: fromPane ? .otherPane : .finder, sameVolume: same,
                                       command: flags.contains(.command), option: flags.contains(.option))
        if flags.contains(.shift) || RightDrag.active { RightDrag.active = false; DispatchQueue.main.async { self.askDropKind(urls, default: kind) }; return true }   // Shift or right-drag: ask
        onDrop?(urls, kind)
        return true
    }

    func tableView(_ tableView: NSTableView, draggingSession s: NSDraggingSession, endedAt p: NSPoint,
                   operation: NSDragOperation) { RightDrag.active = false; reload(); host?.dragEnded() }

    // MARK: pasteboard

    func copyToPasteboard() {
        let pb = NSPasteboard.general; pb.clearContents()
        pb.writeObjects(targetEntries.map { $0.url as NSURL })
    }
    func copyPathToPasteboard(_ urls: [URL]? = nil) {
        let pb = NSPasteboard.general; pb.clearContents()
        pb.setString((urls ?? targetEntries.map(\.url)).map(\.path).joined(separator: "\n"), forType: .string)
    }
    func pasteboardURLs() -> [URL] {
        NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

extension PaneViewController {
    /// Only chords with Cmd/Ctrl/Option are reported (never typed characters, so no text leaks into the log).
    func reportUnhandled(_ e: NSEvent) {
        let m = e.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !m.isDisjoint(with: [.command, .control, .option]), let c = e.charactersIgnoringModifiers?.uppercased(), c.count == 1 else { return }
        let mods = (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
        onUnhandledKey?(mods + c)
    }
}
