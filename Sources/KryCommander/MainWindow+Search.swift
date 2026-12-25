import AppKit
import SwiftUI
import KryCommanderCore

// Search window glue (V14 item 1). Decisions are in Core: FilenameSearch, ContentSearch.
extension MainWindowController {
    /// ⇧⌘F: names, name field focused.
    @objc func search() { showSearch(focusText: false) }
    /// ⌥⌘F: the same window with the Containing text field focused.
    @objc func findInFiles() { showSearch(focusText: true) }

    private func showSearch(focusText: Bool) {
        let root = active.state.folder
        showSheet { close in
            SearchSheet(root: root, focusText: focusText, reveal: { [weak self] url in
                close()
                DispatchQueue.main.async {      // Return reveals the hit in the active pane, cursor on it
                    self?.active.go(to: url.deletingLastPathComponent(), focus: url.lastPathComponent); self?.active.focus()
                }
            }, openEditor: { [weak self] url, line in
                close()
                DispatchQueue.main.async { self?.openEditor(url, line: line) }
            }, duplicates: { [weak self] in close(); DispatchQueue.main.async { self?.findDuplicates() } }, close: close)
        }
    }

    /// Built-in editor on `url`, the line selected (a refusal by Core is a localized message).
    func openEditor(_ url: URL, line: Int) {
        if let open = editors.first(where: { $0.url == url }) { open.showWindow(nil); open.select(line: line); return }
        do {
            let ed = EditorWindowController(try GuardedSave.load(url))
            ed.onClose = { [weak self] c in self?.editors.removeAll { $0 === c } }
            editors.append(ed); ed.showWindow(nil); ed.select(line: line)
        } catch { alert(message(for: error)) }
    }
}
