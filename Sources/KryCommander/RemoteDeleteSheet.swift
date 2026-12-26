import SwiftUI
import KryCommanderCore

/// Confirmation for a delete on a server (V15-AC-20). There is no Trash on a server, so the sheet says "permanent", and neither Return
/// nor Space confirms: Cancel is the default button, Delete Permanently has to be clicked.
struct RemoteDeleteSheet: View {
    let plan: RemotePlan
    let host: String
    let confirm: () -> Void
    let cancel: () -> Void

    private var summary: String {
        L(Plural.key("sync.files", plan.totals.items, locale: uiLocale), plan.totals.items) + ", " + formatBytes(plan.totals.bytes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("sftp.delete.title")).font(.headline)
            Text(L("sftp.delete.text", host)).foregroundStyle(.orange)
            List(Array(plan.items.enumerated()), id: \.offset) { _, n in
                Text(n).font(.system(size: 12, design: .monospaced)).lineLimit(1)
            }.frame(minHeight: 100)
            Text(summary).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("review.cancel"), action: cancel).keyboardShortcut(.defaultAction)
                Button(L("sftp.delete.confirm"), role: .destructive, action: confirm)
            }
        }
        .padding(16).frame(width: 480, height: 360)
        .onExitCommand(perform: cancel)
    }
}
