import AppKit

/// Right-button drag between panes: the drop always asks Copy or Move (like a Shift-drag). A right click that does not
/// move still opens the context menu.
@MainActor enum RightDrag {
    static var active = false   // read once by the drop; reset when a drag starts and when it ends

    /// Tracks a right mouse-down. Returns true when it became a drag; false = a plain click, the caller shows the menu.
    static func track(_ e: NSEvent, in v: NSView & NSDraggingSource, urls: () -> [URL], frame: NSRect) -> Bool {
        let start = e.locationInWindow
        while let n = v.window?.nextEvent(matching: [.rightMouseDragged, .rightMouseUp]) {
            if n.type == .rightMouseUp { return false }
            guard hypot(n.locationInWindow.x - start.x, n.locationInWindow.y - start.y) > 4 else { continue }
            let u = urls(); guard !u.isEmpty else { return true }   // nothing draggable (`..`, server row): swallow the drag
            active = true
            let items = u.map { url -> NSDraggingItem in
                let it = NSDraggingItem(pasteboardWriter: url as NSURL)
                it.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: url.path)); return it
            }
            v.beginDraggingSession(with: items, event: n, source: v)
            return true
        }
        return false
    }
}
