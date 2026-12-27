import AppKit
import UniformTypeIdentifiers
import KryCommanderCore

/// Optional columns (Extension, Kind, Permissions, Owner, Created): header context menu, per pane, persisted in `PaneTabs.columns`.
extension PaneViewController: NSMenuDelegate {
    /// Finder-style kind text (`UTType` localized description); the Core sort reads it through `PaneState.kindName`.
    static let kindText: @Sendable (Entry) -> String = { e in
        if e.kind == .directory { return UTType.folder.localizedDescription ?? "" }
        if e.kind == .symlink { return UTType.aliasFile.localizedDescription ?? "" }
        let ext = (e.name as NSString).pathExtension
        return UTType(filenameExtension: ext)?.localizedDescription ?? (ext.isEmpty ? L("col.kind.document") : L("col.kind.file", ext.uppercased()))
    }

    func extraText(_ id: String, _ e: Entry) -> String {
        switch id {
        case "ext": return Display.fileExtension(e)
        case "kind": return Self.kindText(e)
        case "permissions": return e.permissions.map { Display.permissions($0, kind: e.kind) } ?? ""
        case "owner": return e.owner ?? ""
        case "created": return e.created.map { Display.day($0, locale: uiLocale) } ?? ""
        default: return ""
        }
    }

    /// Call after `state` was replaced (tab switch) and once after the table is built.
    func applyColumns() {
        state.kindName = Self.kindText
        table.headerView?.menu = { let m = NSMenu(); m.delegate = self; return m }()
        let wanted = tabs.columns.map(\.rawValue)
        for c in table.tableColumns where ExtraColumn(rawValue: c.identifier.rawValue) != nil && !wanted.contains(c.identifier.rawValue) {
            table.removeTableColumn(c)
        }
        func fit(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: Theme.mono]).width) + 12 }
        let widths: [String: CGFloat] = ["ext": fit("MMMMMM"), "kind": 140, "permissions": fit("drwxr-xr-x"), "owner": 90, "created": fit("24.12.2026")]
        for (i, id) in wanted.enumerated() {
            if table.tableColumn(withIdentifier: .init(id)) == nil {
                let c = NSTableColumn(identifier: .init(id)); c.width = widths[id] ?? 90; c.minWidth = 40
                let h = ThemedHeaderCell(); h.set(title: L("col." + id), right: false); c.headerCell = h
                c.resizingMask = [.userResizingMask]
                table.addTableColumn(c)
            }
            // fixed order: glyph, name, extras…, size, date
            if let from = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == id }), from != 2 + i { table.moveColumn(from, toColumn: 2 + i) }
        }
        guard isViewLoaded else { return }   // loadView calls this once; touching `view` there would recurse
        table.reloadData(); view.needsLayout = true; updateChrome()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for c in ExtraColumn.allCases {
            let i = NSMenuItem(title: L("col." + c.rawValue), action: #selector(toggleExtraColumn(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = c.rawValue; i.state = tabs.shows(c) ? .on : .off
            menu.addItem(i)
        }
    }

    @objc func toggleExtraColumn(_ item: NSMenuItem) {
        guard let c = (item.representedObject as? String).flatMap(ExtraColumn.init(rawValue:)) else { return }
        syncTab()
        if tabs.shows(c) { tabs.hide(c) } else { tabs.show(c) }
        // hiding the sorted column already put every tab of the pane back on name sort in Core
        if tabs.current.sort != sync.want { sortTo(tabs.current.sort) }
        applyColumns(); refreshView(); onTabsChanged?()
    }
}
