import AppKit
import SwiftUI
import KryCommanderCore

// Compare Files glue (V14 item 2). Decisions are in Core: CompareTargets, FileCompare, TextDiff.
extension MainWindowController {
    /// Menu, `/diff` and the context menu: two marked files, one marked per pane, or the two cursor files.
    @objc func compareFiles() {
        func pane(_ p: PaneViewController) -> CompareTargets.Pane {
            CompareTargets.Pane(marked: p.state.visible.filter { p.state.selection.contains($0.id) }, cursor: p.state.cursorEntry)
        }
        guard left.remote == nil, right.remote == nil else { return sftpUnavailable() }
        guard active.zip == nil, other.zip == nil, !active.isTree, !other.isTree else { return alert(message(for: CoreError.compareTargets("pane"))) }
        do {
            let t = try CompareTargets.resolve(active: pane(active), other: pane(other), activeIsLeft: active === left)
            showDiff(left: t.left, right: t.right)
        } catch { alert(message(for: error)) }
    }

    func showDiff(left l: URL, right r: URL) {
        let model = DiffModel(left: l, right: r)
        let w = NSWindow(contentViewController: NSHostingController(rootView: DiffView(model: model).appTint()))
        w.title = L("diff.title", l.lastPathComponent, r.lastPathComponent)
        w.setContentSize(NSSize(width: 1000, height: 640)); w.styleMask.insert([.resizable, .closable])
        w.isReleasedWhenClosed = false
        diffWindows.append(w)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self, weak w] _ in
            MainActor.assumeIsolated { model.cancel(); self?.diffWindows.removeAll { $0 === w } }
        }
        w.makeKeyAndOrderFront(nil)
    }
}
