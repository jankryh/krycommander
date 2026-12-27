import AppKit
import KryCommanderCore

/// Brief / Tree / Thumbnails glue. Cursor, marks and filter stay in Core (`PaneState`; the tree keeps folder-path marks in
/// `TreeState`), the canvases only draw and forward gestures, so every key, click, drop and menu has one implementation.
extension PaneViewController {
    var mode: ViewMode {
        let m = tabs.current.viewMode
        return (zip != nil || remote != nil) && m == .tree || remote != nil && m == .thumbnails ? .full : m   // no tree or thumbnails of a server
    }
    var isTree: Bool { mode == .tree }
    /// What actions (copy, trash, compress, drag) work on: the tree's folders in Tree mode, else the marks or the cursor.
    var targetEntries: [Entry] { isTree ? tree?.targetEntries ?? [] : state.targets }
    /// The entry under the cursor in any mode (the tree's folder is looked up in its own listing).
    var cursorTarget: Entry? { isTree ? tree.flatMap { t in t.cursorRow.flatMap { t.entries(for: [$0.url]).first } } : state.cursorEntry }
    var cursorURL: URL? { isTree ? tree?.cursorRow?.url : state.cursorEntry?.url }

    func setMode(_ m: ViewMode) {
        guard tabs.current.viewMode != m else { return }
        tabs.current.viewMode = m
        applyMode(); onTabsChanged?()
        if isActive { focus() }
    }

    /// Shows the table or the canvas of the current mode and syncs the header controls.
    func applyMode() {
        let m = mode
        modeControl.selectedSegment = ViewMode.allCases.firstIndex(of: tabs.current.viewMode) ?? 1
        thumbSlider.isHidden = m != .thumbnails
        thumbSlider.integerValue = host?.workspace.thumbnailSize ?? ThumbnailSize.default
        (canvas as? ThumbCanvas)?.cancelAll()
        switch m {
        case .full: canvas = nil; scroll.documentView = table
        case .brief: if !(canvas is BriefCanvas) { canvas = BriefCanvas() }
        case .tree: if !(canvas is TreeCanvas) { canvas = TreeCanvas() }
        case .thumbnails: if !(canvas is ThumbCanvas) { canvas = ThumbCanvas() }
        }
        if m != .tree { tree = nil }
        if let c = canvas { c.pane = self; scroll.documentView = c; scroll.hasHorizontalScroller = m == .brief }
        else { scroll.hasHorizontalScroller = false }
        scroll.autohidesScrollers = true   // Brief: no scrollbars while nothing overflows
        renderMode()
    }

    /// Rebuilds the canvas items from the model. Cheap; called with every refresh.
    func renderMode() {
        guard let c = canvas else { return }
        switch mode {
        case .tree:
            let root = state.folder
            if tree?.root.standardizedFileURL != root.standardizedFileURL {
                treeGen += 1; treePending = []
                tree = TreeState(root: root, showHidden: showHidden, showRoot: true)
            }
            feedTree()
            if tree?.showHidden != showHidden { tree?.showHidden = showHidden }
            if tree?.filter != state.filter { tree?.filter = state.filter }
            guard let t = tree else { return }
            c.items = t.rows.map { CanvasItem(name: $0.name, url: $0.url, isFolder: true, marked: t.marks.contains($0.url.path), depth: $0.depth, expanded: $0.expanded, tint: tint(for: $0.name, folder: true)) }
            c.cursor = t.cursor
        default:
            // items depend on rows, marks, badges and colour rules; `stamp` is cleared where badges or rules change (V16-AC-23)
            if c.stamp != state.revision || c.items.count != state.visible.count {
                c.items = state.visible.map { e in
                    CanvasItem(name: e.name, url: e.url, isFolder: e.kind == .directory, isPackage: e.isPackage, marked: state.selection.contains(e.id), badge: gitBadge(e), cloud: cloudStates[e.url] ?? .local, tags: c is ThumbCanvas ? TagStore.colors(for: e.url) : [], tint: tint(for: e.name, folder: e.kind == .directory))
                }
                c.stamp = state.revision
                c.cursor = state.cursor
            } else if !(c is ThumbCanvas) || (c as? ThumbCanvas)?.folder == state.folder {
                if c.cursor != state.cursor { c.moveCursor(to: state.cursor) }   // cursor move only: two cells, no rebuild
                updateChrome(); return
            } else { c.cursor = state.cursor }
        }
        if let t = c as? ThumbCanvas {
            t.cell = CGFloat(host?.workspace.thumbnailSize ?? ThumbnailSize.default)
            if t.folder != state.folder {
                t.folder = state.folder; t.onNetwork = true      // unknown = network: nothing is requested until the volume is known
                let f = state.folder
                Task { [weak t] in
                    let local = await Task.detached { (try? f.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? false }.value
                    guard let t, t.folder == f else { return }
                    t.onNetwork = !local; t.reload()
                }
            }
        }
        c.reload(); c.scrollToCursor(); updateChrome()   // the tree footer counts the rows just built
    }

    /// Lists the folders the tree is waiting for off the main thread and feeds the results back.
    func feedTree() {
        guard let t = tree else { return }
        let l = lister, gen = treeGen
        for u in t.missing where treePending.insert(u.path).inserted {
            Task { [weak self] in
                let list = await Task.detached { try? l.list(u, showHidden: true) }.value
                guard let self, gen == self.treeGen else { return }
                self.treePending.remove(u.path)
                self.tree?.supply(u, list); self.renderMode()
            }
        }
    }

    @objc func modeChanged() { setMode(ViewMode.allCases[max(modeControl.selectedSegment, 0)]) }
    @objc func thumbSizeChanged() { host?.setThumbnailSize(thumbSlider.integerValue) }

    // MARK: keys (arrows depend on the mode: ADR 0004)

    /// nil = not a mode key, the normal handler goes on.
    func modeKey(_ event: NSEvent, _ mods: NSEvent.ModifierFlags) -> Bool? {
        let plain = mods.isEmpty, shift = mods == .shift
        guard plain || shift, zip == nil || mode != .tree else { return nil }
        if isTree, var t = tree {
            guard plain else { return event.keyCode == 123 || event.keyCode == 124 ? true : nil }
            switch event.keyCode {
            case 126: t.move(.up)
            case 125: t.move(.down)
            case 116: t.move(.pageUp(pageRows))
            case 121: t.move(.pageDown(pageRows))
            case 115: t.move(.home)
            case 119: t.move(.end)
            case 124: t.right()
            case 123: t.left()
            case 36, 76: tree = t; enterTreeCursor(); return true
            case 49 where state.filter.isEmpty: t.toggleMark(); t.move(.down)
            case 53 where state.filter.isEmpty && sizing.isEmpty: t.clearMarks()
            default: return nil
            }
            tree = t; refreshView(); return true
        }
        let move: CursorMove
        switch (mode, event.keyCode) {
        case (.brief, 123): move = .pageUp(briefRows)
        case (.brief, 124): move = .pageDown(briefRows)
        case (.thumbnails, 123): move = .up
        case (.thumbnails, 124): move = .down
        case (.thumbnails, 126): move = .pageUp(thumbColumns)
        case (.thumbnails, 125): move = .pageDown(thumbColumns)
        default: return nil
        }
        if shift { state.extend(move) } else { state.move(move) }
        refreshView(); return true
    }

    var pageRows: Int { max(1, Int(scroll.contentView.bounds.height / max(Theme.rowHeight, 1)) - 1) }
    private var briefRows: Int { (canvas as? BriefCanvas)?.layout.rowsPerColumn ?? 1 }
    private var thumbColumns: Int { (canvas as? ThumbCanvas)?.columns ?? 1 }

    /// Return in Tree: the tab goes into the cursor folder and the tree re-roots there.
    func enterTreeCursor() { if let u = tree?.enterTarget { go(to: u) } }

    // MARK: mouse

    func canvasMouseDown(_ event: NSEvent, index: Int?, disclosure: Bool) {
        setActive(true)
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if isTree {
            if let i = index, var t = tree {
                if mods == .command { t.toggleMark(row: i) }
                else if disclosure, t.rows.indices.contains(i) { t.click(row: i); t.rows[i].expanded ? t.left() : t.right() }
                else { t.click(row: i) }
                tree = t
                if event.clickCount == 2, mods.isEmpty, !disclosure { enterTreeCursor(); return }
            }
        } else if let i = index {
            if mods == .command { state.toggleMark(row: i) } else if mods == .shift { state.markRange(toRow: i) } else { state.click(row: i) }
            if event.clickCount == 2, mods.isEmpty { activateCursor(); return }
        }
        refreshView(); focus()
    }

    /// Files a drag out of a canvas carries: the marked ones when the dragged row is marked, else only that row.
    func dragURLs(index: Int) -> [URL] {
        if remote != nil { return [] }       // server rows are copied with ⇧⌘C, never dragged
        if isTree, let t = tree, t.rows.indices.contains(index) {
            return t.marks.contains(t.rows[index].url.path) ? t.targets : [t.rows[index].url]
        }
        guard state.visible.indices.contains(index), state.visible[index].name != PaneState.parentRowName else { return [] }
        return state.selection.contains(state.visible[index].id) ? state.targets.map(\.url) : [state.visible[index].url]
    }

    func performDrop(_ info: any NSDraggingInfo) -> Bool {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
        else { return false }
        return acceptDropped(urls, fromPane: info.draggingSource is ItemCanvas || (info.draggingSource as? NSTableView) is PaneTableView)
    }
}

extension PaneViewController {
    /// The colour rule's text colour for a name in Brief, Tree and Thumbnails (Full reads the same rules in its cell).
    func tint(for name: String, folder: Bool) -> NSColor? { Theme.ruleColor(host?.workspace.colorRules.match(name: name, isDirectory: folder)) }
}

extension PaneViewController {
    /// Shift-drop: a menu at the pointer offers Copy or Move (the usual choice is preselected), Esc cancels.
    func askDropKind(_ urls: [URL], default kind: OperationKind) {
        let m = NSMenu(), host: NSView = mode == .full ? table : (canvas ?? table)
        for k in [OperationKind.copy, .move] {
            let i = NSMenuItem(title: L(k == .copy ? "act.copy" : "act.move"), action: nil, keyEquivalent: "")
            i.target = DropChoice.shared; i.action = #selector(DropChoice.pick(_:)); i.representedObject = { [weak self] in self?.onDrop?(urls, k) } as () -> Void
            m.addItem(i)
        }
        m.addItem(.separator()); m.addItem(withTitle: L("review.cancel"), action: nil, keyEquivalent: "")
        let at = host.convert(host.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        m.popUp(positioning: m.items[kind == .move ? 1 : 0], at: at, in: host)
    }
}
