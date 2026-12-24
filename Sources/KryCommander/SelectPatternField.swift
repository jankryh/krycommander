import AppKit
import KryCommanderCore

/// Total Commander mouse and pattern selection. Every decision is in Core's PaneState; this maps events to it.

extension PaneViewController {
    /// Cmd+click toggles, Shift+click marks a range (no drag, no inline rename); a plain click keeps the
    /// native behaviour (cursor, drag, double-click) and then sets the range anchor. Returns true when handled.
    func handleMouseDown(_ event: NSEvent, row: Int) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard row >= 0, zip == nil else { return false }
        setActive(true)
        if mods == .command { state.toggleMark(row: row) } else if mods == .shift { state.markRange(toRow: row) } else { return false }
        refreshView(); focus(); return true
    }

    /// `+` / `-` ask for a pattern (pre-filled), `*` inverts. Only called when the filter field is empty.
    func selectByPattern(select: Bool) {
        let alert = NSAlert()
        alert.messageText = L(select ? "select.title" : "deselect.title")
        let field = NSTextField(string: state.defaultSelectPattern)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: L("select.ok")); alert.addButton(withTitle: L("select.cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        state.markMatching(field.stringValue, select: select); refreshView()
    }
}
