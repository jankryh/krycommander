import AppKit
import KryCommanderCore

// Branch view glue (V14 item 4). Planning is Core (`Planner.copy(branch:)`, `move(branch:)`, `batchRename`).
extension MainWindowController {
    @objc func branchView() { active.toggleBranch() }

    /// Copy / move of branch rows: the relative subfolders are recreated in the target; the normal review sheet follows.
    func reviewBranch(_ kind: OperationKind, _ entries: [Entry], into folder: URL) {
        do throws(CoreError) {
            present(kind == .move ? try planner.move(branch: entries, into: folder, policy: .stopOnConflict)
                                  : try planner.copy(branch: entries, into: folder, policy: .stopOnConflict))
        } catch { alert(message(for: error)) }
    }

    /// Names of every folder the renamed items live in (branch view), so a clash is checked per folder.
    func existingNames(for items: [RenameItem]) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for f in Set(items.map { $0.url.deletingLastPathComponent().standardizedFileURL.path }) {
            out[f] = Set((try? FileManager().contentsOfDirectory(atPath: f)) ?? [])
        }
        return out
    }
}
