import Foundation
import KryCommanderCore

/// What a loader copies on the main thread so `PaneState.prepare` can run in `Task.detached` (V16-AC-18).
struct PrepareInput: Sendable {
    let sort: SortSpec, folderSizes: [String: Int64], kind: @Sendable (Entry) -> String
    func prepare(_ entries: [Entry]) -> PreparedListing { PaneState.prepare(entries, sort: sort, folderSizes: folderSizes, kind: kind) }
}

extension PaneViewController {
    var prepareInput: PrepareInput { PrepareInput(sort: state.sort, folderSizes: state.folderSizes, kind: state.kindName) }
}
