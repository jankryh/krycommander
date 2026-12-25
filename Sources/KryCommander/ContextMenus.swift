import AppKit
import KryCommanderCore

/// Closure-backed menu item (NSMenuItem.target is weak, so the box is also kept in `representedObject`).
private final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

private func item(_ key: String, enabled: Bool = true, checked: Bool = false, _ run: @escaping () -> Void) -> NSMenuItem {
    let a = MenuAction(run)
    let i = NSMenuItem(title: L(key), action: enabled ? #selector(MenuAction.fire) : nil, keyEquivalent: "")
    i.target = a; i.representedObject = a; i.state = checked ? .on : .off
    return i
}

/// Row and empty-space menus (right-click). Which entries an action touches is decided in Core:
/// `PaneState.contextTargets(row:)`. Every action goes through the same window-controller path as its main-menu command.
extension PaneViewController {
    func contextMenu(forRow row: Int) -> NSMenu? {
        guard zip == nil, let host else { return nil }
        if remote != nil { return remoteMenu(forRow: row, host: host) }
        setActive(true)
        let targets = isTree ? (tree?.contextTargets(row: row) ?? []) : state.contextTargets(row: row)
        if isTree, row >= 0 { renderMode() }
        guard !targets.isEmpty else { return backgroundMenu() }       // `..` or below the rows: the empty-space menu
        refreshView()
        let urls = targets.map(\.url), single = targets.count == 1
        let m = NSMenu()
        m.addItem(item("menu.open") { [weak self] in self?.activateCursor() })
        let ow = NSMenuItem(title: L("menu.openWith"), action: nil, keyEquivalent: "")
        if single { ow.submenu = Launchers.openWithMenu(for: urls[0], target: self, action: #selector(openWithPicked(_:))) }
        m.addItem(ow)
        m.addItem(item("menu.quickLook") { [weak host] in host?.quickLook() })
        m.addItem(item("ctx.showInFinder") { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        if single { m.addItem(item("ctx.addFavorite") { [weak host] in host?.addFavorite(urls[0]) }) }   // a file adds its parent
        m.addItem(.separator())
        m.addItem(item("menu.copy") { [weak host] in host?.transfer(.copy, urls) })
        m.addItem(item("menu.move") { [weak host] in host?.transfer(.move, urls) })
        m.addItem(item("menu.rename", enabled: single) { [weak host] in host?.rename() })
        m.addItem(item("menu.clone", enabled: single) { [weak host] in host?.clone() })
        m.addItem(item("ctx.compress") { [weak host] in host?.zip(targets) })      // other pane, like ⇧⌘A
        m.addItem(.separator())
        m.addItem(item("menu.copyPath") { [weak self] in self?.copyPathToPasteboard(urls) })
        m.addItem(item("ctx.compareFiles") { [weak host] in host?.compareFiles() })
        if single, ["sha256", "sha1", "md5"].contains(urls[0].pathExtension.lowercased()) {
            m.addItem(item("menu.verifyChecksum") { [weak host] in host?.verifyChecksum(file: urls[0]) })
        }
        let offered = CloudActions.available(for: targets.map { cloudStates[$0.url] ?? .local })   // cached states: no I/O here
        if offered.contains(.download) { m.addItem(item("menu.cloudDownload") { [weak host] in host?.cloudDownload() }) }
        if offered.contains(.evict) { m.addItem(item("menu.cloudEvict") { [weak host] in host?.cloudEvict() }) }
        m.addItem(item("ctx.getInfo") { Self.showInfo(urls) })
        let tags = NSMenuItem(title: L("ctx.tags"), action: nil, keyEquivalent: ""); tags.submenu = tagsMenu(for: urls); m.addItem(tags)
        m.addItem(.separator())
        m.addItem(item("menu.trash") { [weak host] in host?.trash(urls) })
        return m
    }

    func backgroundMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("menu.newFolder") { [weak host] in host?.newFolder() })
        m.addItem(item("menu.pbPaste", enabled: !pasteboardURLs().isEmpty) { [weak host] in host?.paste() })
        m.addItem(item("menu.openTerminal") { [weak host] in host?.openTerminal() })
        m.addItem(item("menu.hidden", checked: showHidden) { [weak host] in host?.toggleHidden() })
        let sort = NSMenuItem(title: L("ctx.sortBy"), action: nil, keyEquivalent: ""), sub = NSMenu()
        for (key, k) in [("col.name", SortKey.name), ("col.date", .date), ("col.size", .size)] {
            sub.addItem(item(key, checked: state.sort.key == k) { [weak self] in self?.sort(k) })
        }
        sort.submenu = sub; m.addItem(sort)
        return m
    }

    /// Finder's "Show Info" service (no Apple Events permission); falls back to revealing the items.
    static func showInfo(_ urls: [URL]) {
        let pb = NSPasteboard(name: .init("dev.kryhut.krycommander.info"))
        pb.clearContents(); pb.writeObjects(urls as [NSURL])
        if !NSPerformService("Finder/Show Info", pb) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}

extension PaneViewController {
    /// Right-click in a server pane: only what a server supports (no Trash, no Quick Look, no Open With).
    func remoteMenu(forRow row: Int, host: MainWindowController) -> NSMenu {
        setActive(true)
        let targets = state.contextTargets(row: row)
        refreshView()
        let m = NSMenu()
        if !targets.isEmpty {
            m.addItem(item("menu.open") { [weak self] in self?.activateCursor() })
            m.addItem(item("menu.copy") { [weak host] in host?.transfer(.copy) })
            m.addItem(item("menu.rename", enabled: targets.count == 1) { [weak host] in host?.rename() })
            m.addItem(item("sftp.delete.menu") { [weak host] in host?.remoteDelete() })
            m.addItem(.separator())
        }
        m.addItem(item("menu.newFolder") { [weak host] in host?.newFolder() })
        m.addItem(item("menu.refresh") { [weak host] in host?.refresh() })
        m.addItem(item("menu.hidden", checked: showHidden) { [weak host] in host?.toggleHidden() })
        m.addItem(.separator())
        m.addItem(item("sftp.disconnect") { [weak host] in host?.sftpDisconnect() })
        return m
    }
}
