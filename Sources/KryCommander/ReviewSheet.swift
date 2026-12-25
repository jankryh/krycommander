import SwiftUI
import AppKit
import KryCommanderCore

/// Renders an OperationPlan. The policy picker asks Core (`Planner.replan`) for a new plan; nothing is edited here.
struct ReviewSheet: View {
    @State var plan: OperationPlan
    let replan: (ConflictPolicy) -> OperationPlan?
    let confirm: (OperationPlan) -> Void
    let cancel: () -> Void
    @State private var armed = false          // Return from the key press that opened the sheet must not confirm
    @State private var showDetails = false

    private var title: String {
        switch plan.kind { case .move: L("review.move"); case .trash: L("review.trash"); case .batchRename: L("review.batchRename"); default: L("review.copy") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if let d = plan.destinationFolder, plan.kind != .rename, plan.kind != .batchRename { Text("\(L("review.destination")): \(d.path)").lineLimit(2) }
            Text(L("review.totals", plan.totals.items, formatBytes(plan.totals.bytes))).foregroundStyle(.secondary)
            if plan.cloneCopy { Text(L("review.cloneNote")).foregroundStyle(.secondary).font(.system(size: 11)) }
            List(plan.topLevel, id: \.source) { n in
                Text("\(n.source.path)  (\(n.items), \(formatBytes(n.bytes)))").font(.system(size: 12)).lineLimit(1)
            }.frame(minHeight: 100)
            if !plan.conflicts.isEmpty {
                Divider()
                Text(L("review.conflicts", plan.conflicts.count)).bold()
                ForEach(plan.conflictExamples, id: \.destination) { Text($0.destination.path).font(.system(size: 11)).lineLimit(1) }
                DisclosureGroup(L("review.details"), isExpanded: $showDetails) {
                    List(plan.conflicts, id: \.destination) { Text($0.destination.path).font(.system(size: 11)) }.frame(height: 120)
                }
                Picker(L("review.policy"), selection: Binding(get: { plan.policy }, set: { if let p = replan($0) { plan = p } })) {
                    Text(L("review.policy.skip")).tag(ConflictPolicy.skip)
                    Text(L("review.policy.replaceOlder")).tag(ConflictPolicy.replaceOlder)
                    Text(L("review.policy.replaceAll")).tag(ConflictPolicy.replaceAll)
                    Text(L("review.policy.keepBoth")).tag(ConflictPolicy.keepBoth)
                }
                if plan.policy == .replaceAll, plan.newerReplacedCount > 0 {
                    Text(L("review.warnNewer", plan.newerReplacedCount)).foregroundStyle(.orange)
                }
            }
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("review.confirm")) { confirm(plan) }
                    .keyboardShortcut(.defaultAction).disabled(!armed)
            }
        }
        .padding(16).frame(width: 560, height: plan.conflicts.isEmpty ? 340 : 520)
        // Armed once Return is up: at appear time if it already is, else on the Return key-up.
        // Repeats and other keys' key-ups (Cmd/Shift release) never arm; auto-repeat keyDowns are swallowed.
        .onAppear {
            let returnDown = CGEventSource.keyState(.combinedSessionState, key: 36) || CGEventSource.keyState(.combinedSessionState, key: 76)
            if !returnDown { armed = true; return }
            var monitor: Any?
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .keyDown]) { e in
                if e.type == .keyDown, e.isARepeat, e.keyCode == 36 || e.keyCode == 76 { return nil }   // swallow repeats
                if e.type == .keyUp, e.keyCode == 36 || e.keyCode == 76 {
                    armed = true; if let m = monitor { NSEvent.removeMonitor(m) }
                }
                return e
            }
        }
    }
}
