import AppKit
import KryCommanderCore

/// M2 pane features kept out of PaneViewController: folder sizes, zoom, inline rename.
/// Each one only maps events to Core calls (FolderSizer, ZoomLevel, Naming/Planner).
extension PaneViewController {
    // MARK: folder sizes — Cmd+L, cancellable, cached by FileMark in Core

    func sizeText(_ e: Entry) -> String {
        if let s = e.size { return formatBytes(s) }
        if sizing.contains(e.name) { return L("size.computing") }
        if let b = state.folderSizes[e.name] { return formatBytes(b) + (partialSizes.contains(e.name) ? "+" : "") }
        return "—"
    }

    /// Computes the size of `folders` (default: the targets that are folders). Navigating away or Escape cancels.
    func computeSizes(_ folders: [Entry]? = nil) {
        let list = (folders ?? state.targets).filter { $0.kind == .directory && $0.name != PaneState.parentRowName }
        guard !list.isEmpty else { return }
        sizeTask?.cancel()
        let sizer = self.sizer
        sizing = Set(list.map(\.name)); table.reloadData()
        sizeTask = Task { [weak self] in
            for e in list {
                do {
                    let s = try await sizer.size(of: e.url)
                    guard let self, !Task.isCancelled else { return }
                    self.state.folderSizes[e.name] = s.bytes
                    if let t = self.sync.sizesChanged(self.state) { self.prepareAndSettle(t) }
                    if s.partial { self.partialSizes.insert(e.name) }
                } catch { break }       // cancelled (or unreadable): leave the row without a size
                self?.sizing.remove(e.name)
                self?.refreshView()
            }
            self?.sizing = []; self?.refreshView()
        }
    }

    func cancelSizes() { sizeTask?.cancel(); sizing = []; refreshView() }

    // MARK: zoom — ZoomLevel in Core, Theme.applyZoom in the app

    /// Longest date in the UI language at the current zoom, plus the cell's 6 pt padding on each side and slack.
    static func dateColumnWidth() -> CGFloat {
        let sample = DateComponents(calendar: .current, year: 2026, month: 12, day: 24, hour: 23, minute: 59).date ?? Date()
        return ceil((formatDate(sample) as NSString).size(withAttributes: [.font: Theme.paneFont]).width) + 24
    }

    func applyZoom() {
        func fit(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: Theme.paneFont]).width) + 12 }
        for c in table.tableColumns {
            switch c.identifier.rawValue {
            case "glyph": let w = fit("[/]"); c.minWidth = w; c.maxWidth = w; c.width = w
            // Size and Date stay user-resizable: zoom only raises the minimum (a full date always fits).
            case "size": c.minWidth = fit("0 B"); c.width = max(c.width, c.minWidth)
            case "date": c.minWidth = Self.dateColumnWidth(); c.width = max(c.width, c.minWidth)
            default: continue
            }
        }
        table.rowHeight = Theme.rowHeight
        table.headerView?.frame.size.height = Theme.rowHeight
        table.reloadData()
    }

    // MARK: inline rename — Cmd+Shift+R, or a slow second click on the already-selected name (Finder style)

    /// Name of the row under the cursor at the previous single click and when it happened.
    private static var lastClick: (name: String, at: TimeInterval)?

    @objc func rowClicked() {
        let row = table.clickedRow, now = ProcessInfo.processInfo.systemUptime
        // A click on another row while editing: the reloaded table dropped the field, so end the edit here.
        if let editing = renameEditing, row >= 0, row < state.visible.count, state.visible[row].name != editing.name {
            renameEditing = nil
        }
        guard row >= 0, row < state.visible.count, table.clickedColumn == table.column(withIdentifier: .init("name")),
              let e = state.cursorEntry, e.name == state.visible[row].name, renameEditing == nil else {
            Self.lastClick = row >= 0 && row < state.visible.count ? (state.visible[row].name, now) : nil; return
        }
        defer { Self.lastClick = (e.name, now) }
        guard let last = Self.lastClick, last.name == e.name else { return }
        let gap = now - last.at
        // shortcut: fixed slow-click window (system double-click interval .. 3 s); upgrade to a timer if it feels off
        guard gap > NSEvent.doubleClickInterval, gap < 3 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval) { [weak self] in
            guard let self, self.state.cursorEntry?.name == e.name, self.renameEditing == nil else { return }
            self.beginInlineRename()
        }
    }

    func beginInlineRename() {
        guard canvas == nil, remote == nil else { host?.renameSheet(); return }   // inline editing needs a table cell; other modes use the sheet
        guard let row = state.cursor, state.cursorEntry != nil,
              let cell = table.view(atColumn: table.column(withIdentifier: .init("name")), row: row, makeIfNecessary: true) as? NSTableCellView,
              let tf = cell.textField else { return }
        tf.isEditable = true; tf.isSelectable = true; tf.delegate = self
        tf.stringValue = state.visible[row].name
        renameEditing = state.visible[row]
        view.window?.makeFirstResponder(tf)
        if let ed = tf.currentEditor() { ed.selectedRange = NSRange(location: 0, length: (Naming.stem(of: tf.stringValue) as NSString).length) }
    }

    /// Return validates through Core; an error stays inline and the edit stays open. Escape cancels.
    func renameCommand(_ tf: NSTextField, _ sel: Selector) -> Bool {
        guard let e = renameEditing else { return false }
        if sel == #selector(NSResponder.cancelOperation(_:)) { endRename(tf); return true }
        guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        let new = tf.stringValue
        if new == e.name { endRename(tf); return true }
        let others = Set(state.visible.map(\.name)).subtracting([e.name, PaneState.parentRowName])
        do throws(CoreError) { try Naming.validate(new, existing: others) }
        catch {
            tf.textColor = .systemRed; tf.toolTip = message(for: error)
            onStatus?(message(for: error)); NSSound.beep()
            return true
        }
        endRename(tf); onRename?(new, e.url)
        return true
    }

    private func endRename(_ tf: NSTextField) {
        renameEditing = nil; tf.isEditable = false; tf.textColor = Theme.text; tf.toolTip = nil
        refreshView(); focus()
    }

    /// Editing ended without Return/Escape (click elsewhere, Tab): commit like Finder if the name is valid,
    /// otherwise cancel. Without this `renameEditing` stayed set and no later slow click started a rename.
    func renameDidEndEditing(_ tf: NSTextField) {
        guard let e = renameEditing else { return }
        let new = tf.stringValue
        let others = Set(state.visible.map(\.name)).subtracting([e.name, PaneState.parentRowName])
        let valid = new != e.name && (try? Naming.validate(new, existing: others)) != nil
        renameEditing = nil; tf.isEditable = false; tf.textColor = Theme.text; tf.toolTip = nil
        if valid { onRename?(new, e.url) }
        refreshView()
    }
}
