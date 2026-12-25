import AppKit
import KryCommanderCore

/// Text editor window (M3-AC-08). Loading, stale/format/JSON checks and the write are Core (`GuardedSave`);
/// this class only confirms, shows errors and keeps the text when a save fails.
@MainActor final class EditorWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate {
    private var loaded: LoadedText
    private let tv = NSTextView()
    private var dirty = false { didSet { window?.isDocumentEdited = dirty } }
    var onClose: ((EditorWindowController) -> Void)?
    var url: URL { loaded.url }

    init(_ loaded: LoadedText) {
        self.loaded = loaded
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = L("edit.title", loaded.url.lastPathComponent); w.center()
        super.init(window: w)
        let sv = NSScrollView(); sv.hasVerticalScroller = true; sv.drawsBackground = true; sv.backgroundColor = Theme.paneBg
        tv.isEditable = true; tv.isRichText = false; tv.allowsUndo = true; tv.usesFindBar = true
        tv.font = Theme.paneFont; tv.textColor = Theme.text; tv.backgroundColor = Theme.paneBg; tv.insertionPointColor = Theme.accent
        tv.isAutomaticQuoteSubstitutionEnabled = false; tv.isAutomaticDashSubstitutionEnabled = false; tv.isAutomaticTextReplacementEnabled = false
        tv.isVerticallyResizable = true; tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.string = loaded.text; tv.delegate = self
        sv.documentView = tv
        w.contentView = sv
        w.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func textDidChange(_ n: Notification) { dirty = true }

    /// Selects and scrolls to a 1-based line (from the content search).
    func select(line: Int) {
        let ns = tv.string as NSString
        var idx = 0, loc = 0
        while idx < line - 1, loc < ns.length { loc = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0))); idx += 1 }
        let r = ns.lineRange(for: NSRange(location: min(loc, ns.length), length: 0))
        tv.setSelectedRange(r); tv.scrollRangeToVisible(r); window?.makeFirstResponder(tv)
    }

    /// Cmd+S: confirm with the path, then Core writes. A failure leaves the editor content untouched.
    @objc func save() {
        let a = NSAlert()
        a.messageText = L("edit.saveConfirm", loaded.url.lastPathComponent); a.informativeText = loaded.url.path
        a.addButton(withTitle: L("edit.save")); a.addButton(withTitle: L("edit.cancel"))
        a.beginSheetModal(for: window!) { [self] r in if r == .alertFirstButtonReturn { _ = write() } }
    }

    /// Returns true when the bytes are on disk.
    private func write() -> Bool {
        let text = tv.string
        do {
            let bytes = try GuardedSave.save(loaded, newText: text)
            loaded = loaded.rebased(onto: bytes, text: text); dirty = false
            return true
        } catch {
            let e = NSAlert(); e.messageText = L("edit.saveFailed", message(for: error)); e.alertStyle = .warning
            e.beginSheetModal(for: window!); return false
        }
    }

    /// Unsaved changes: Save / Discard / Cancel. Save closes only after a successful write.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard dirty else { return true }
        let a = NSAlert(); a.messageText = L("edit.unsaved"); a.informativeText = L("edit.unsavedInfo", loaded.url.lastPathComponent)
        a.addButton(withTitle: L("edit.save")); a.addButton(withTitle: L("edit.discard")); a.addButton(withTitle: L("edit.cancel"))
        a.beginSheetModal(for: sender) { [self] r in
            switch r {
            case .alertFirstButtonReturn: if write() { sender.close() }
            case .alertSecondButtonReturn: dirty = false; sender.close()
            default: break
            }
        }
        return false
    }
    func windowWillClose(_ n: Notification) { onClose?(self) }
}
