import AppKit
import SwiftUI
import KryCommanderCore

// Duplicates mode and the Git Column toggle (V15 part B). Decisions are in Core: DuplicateFinder, DuplicateGroups, GitStatus.
extension MainWindowController {
    /// `/dupes`: the search window in Duplicates mode, rooted at the active pane folder.
    @objc func findDuplicates() {
        if sftpBlocked() { return }
        let root = active.state.folder, hidden = showHidden
        showSheet { close in
            DuplicatesView(root: root, showHidden: hidden, reveal: { [weak self] url in
                close()
                DispatchQueue.main.async { self?.active.go(to: url.deletingLastPathComponent(), focus: url.lastPathComponent); self?.active.focus() }
            }, review: { [weak self] plan in
                DispatchQueue.main.async { self?.present(plan) }       // the normal review sheet -> queue -> journal (⌘Z)
            }, back: { [weak self] in close(); DispatchQueue.main.async { self?.search() } }, close: close)
        }
    }

    /// View → Git Column (`/git`): on by default, saved in the workspace.
    @objc func toggleGitColumn() {
        workspace.gitColumn.toggle()
        for p in [left, right] { p.refreshGit() }
        persist()
        // the column only appears inside a git repository: say so, otherwise the click looks like it did nothing
        active.footerLabel.stringValue = L(workspace.gitColumn ? "git.column.on" : "git.column.off")
    }
}
