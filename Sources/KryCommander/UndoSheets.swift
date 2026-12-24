import SwiftUI
import KryCommanderCore

/// Shows the exact undo steps before anything runs (M2-AC-15). Confirm runs, Cancel does nothing.
struct UndoSheet: View {
    let plan: UndoPlan
    let confirm: () -> Void
    let cancel: () -> Void

    static func describe(_ s: UndoStep) -> String {
        switch s {
        case .recreateFolder(let u): L("undo.step.recreate", u.path)
        case .restore(_, let to): L("undo.step.restore", to.path)
        case .moveBack(let from, let to, _): L("undo.step.moveBack", from.path, to.path)
        case .trash(let u, _): L("undo.step.trash", u.path)
        case .trashEmptyFolder(let u): L("undo.step.trashFolder", u.path)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("undo.title")).font(.headline)
            Text(L("undo.steps", plan.steps.count)).foregroundStyle(.secondary)
            List(Array(plan.steps.enumerated()), id: \.offset) { _, s in
                Text(Self.describe(s)).font(.system(size: 12, design: .monospaced)).lineLimit(2)
            }.frame(minHeight: 120)
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("undo.confirm"), action: confirm).keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 600, height: 380)
    }
}

/// `/operations`: recent operations, each row with an Undo button that opens the same review.
struct OperationsListSheet: View {
    let records: [OperationRecord]
    let canUndo: (OperationRecord) -> Bool
    let undo: (OperationRecord) -> Void
    let undoBatch: (UUID) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("operations.title")).font(.headline)
            List(records.reversed().prefix(100).map { $0 }, id: \.id) { r in
                HStack {
                    Text(Display.date(r.started)).foregroundStyle(.secondary)
                    Text(r.kind.rawValue)
                    if r.batchID != nil { Text(L("operations.batch")).foregroundStyle(.secondary) }
                    Text(r.items.first.map { ($0 as NSString).lastPathComponent } ?? "").lineLimit(1)
                    Spacer()
                    Text(r.status?.rawValue ?? L("operations.interrupted")).foregroundStyle(.secondary)
                    Button(L("undo.button")) { undo(r) }.disabled(!canUndo(r))
                    if let b = r.batchID {
                        Button(L("ai.undoBatch.button")) { undoBatch(b) }
                            .disabled(!records.contains { $0.batchID == b && canUndo($0) })
                    }
                }.font(.system(size: 12, design: .monospaced))
            }.frame(minHeight: 200)
            HStack { Spacer(); Button(L("review.cancel"), action: close).keyboardShortcut(.cancelAction) }
        }.padding(16).frame(width: 760, height: 420)
    }
}
