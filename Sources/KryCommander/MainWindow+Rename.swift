import AppKit
import KryCommanderCore

// Multi-Rename glue (V13 item 2). Decisions are in Core: MultiRename, Planner.batchRename, the queue.
extension MainWindowController {
    /// Menu item and palette entry: two or more marked items open the sheet, otherwise the normal single rename.
    @objc func multiRename() {
        let marked = active.targetEntries
        guard marked.count >= 2, active.zip == nil else { rename(); return }
        let items = marked.map { RenameItem(url: $0.url, modified: $0.modified, isDirectory: $0.kind == .directory) }
        let existing = Set((try? FileManager().contentsOfDirectory(atPath: active.state.folder.path)) ?? [])
        showSheet { close in
            MultiRenameSheet(spec: workspace.multiRename, items: items, existing: existing, existingIn: active.inBranch ? existingNames(for: items) : [:], start: { [weak self] spec, pairs in
                close()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.workspace.multiRename = spec; self.persist()
                    do throws(CoreError) { self.present(try self.planner.batchRename(pairs)) } catch { self.alert(message(for: error)) }
                }
            }, cancel: close)
        }
    }
}
