import AppKit
import SwiftUI
import KryCommanderCore

// Compare & Sync glue (V13 item 4). Decisions are in Core: FolderCompare, SyncPlanner, ExternalDiff, the queue.
extension MainWindowController {
    @objc func compareFolders() {
        guard left.remote == nil, right.remote == nil else { return sftpUnavailable() }
        let model = SyncModel(left: left.state.folder, right: right.state.folder)
        let view = SyncView(model: model, apply: { [weak self] res in self?.reviewSync(res) }, openDiff: { [weak self] row in
            guard let l = row.left?.url, let r = row.right?.url, row.status == .different else { return }
            self?.showDiff(left: l, right: r)      // the compare window; FileMerge is its button
        })
        let w = NSWindow(contentViewController: NSHostingController(rootView: view.appTint()))
        w.title = L("sync.title"); w.setContentSize(NSSize(width: 900, height: 600)); w.styleMask.insert([.resizable, .closable])
        w.isReleasedWhenClosed = false
        syncWindow = w
        w.makeKeyAndOrderFront(nil)
    }

    func reviewSync(_ result: CompareResult) {
        do throws(CoreError) {
            let plans = try SyncPlanner.plans(result, planner: planner)
            showSheetOn(syncWindow) { close in
                SyncReviewSheet(plans: plans, confirm: { [weak self] in close(); self?.ops.run(batch: plans, title: L("sync.job")) },
                                cancel: close)
            }
        } catch { alert(message(for: error)) }
    }

    private func showSheetOn<V: View>(_ host: NSWindow?, _ make: (_ close: @escaping () -> Void) -> V) {
        guard let host else { showSheet(make); return }
        var sheet: NSWindow?
        let close: () -> Void = { if let s = sheet { host.endSheet(s) } }
        sheet = NSWindow(contentViewController: NSHostingController(rootView: make(close).appTint()))
        host.beginSheet(sheet!)
    }
}
