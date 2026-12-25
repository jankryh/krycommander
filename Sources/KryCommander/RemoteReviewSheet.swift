import SwiftUI
import KryCommanderCore

struct RemoteOption: Identifiable {
    let id: String, key: String
}

/// State of a transfer review: the plan Core made, and the plan again when the conflict choice changes (a new `RemotePlanner` run).
@MainActor final class RemoteReviewModel: ObservableObject {
    @Published var plan: RemotePlan
    @Published var choice: String
    @Published var busy = false
    @Published var error: String?
    private let replan: @Sendable (String) async throws -> RemotePlan
    private var turn = 0

    init(plan: RemotePlan, choice: String, replan: @escaping @Sendable (String) async throws -> RemotePlan) {
        self.plan = plan; self.choice = choice; self.replan = replan
    }

    func choose(_ id: String) {
        choice = id; busy = true; error = nil
        turn += 1
        let mine = turn
        Task {
            do { let p = try await self.replan(id); if mine == self.turn { self.plan = p } }
            catch { if mine == self.turn { self.error = sftpMessage(error) } }
            if mine == self.turn { self.busy = false }
        }
    }
}

/// Review for a download or an upload (V15-AC-19). Plans come from Core `RemotePlanner`; nothing is edited here.
struct RemoteReviewSheet: View {
    @ObservedObject var model: RemoteReviewModel
    let title: String
    let destination: String
    let options: [RemoteOption]
    let confirm: (RemotePlan) -> Void
    let cancel: () -> Void

    private var summary: String {
        let t = model.plan.totals
        return L(Plural.key("sync.files", t.items, locale: uiLocale), t.items) + ", " + formatBytes(t.bytes)
    }

    var body: some View {
        let plan = model.plan
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text("\(L("review.destination")): \(destination)").lineLimit(2)
            List(Array(plan.items.enumerated()), id: \.offset) { _, n in
                Text(n).font(.system(size: 12, design: .monospaced)).lineLimit(1)
            }.frame(minHeight: 100)
            if plan.steps.isEmpty { Text(L("sftp.review.nothing")).foregroundStyle(.secondary) } else { Text(summary).font(.caption).foregroundStyle(.secondary) }
            if plan.isPermanent { Text(L("sftp.review.permanent")).foregroundStyle(.orange) }
            if !plan.excluded.isEmpty {
                Text(L("sftp.review.excluded", plan.excluded.count)).bold()
                ForEach(Array(plan.excluded.prefix(20).enumerated()), id: \.offset) { _, x in
                    Text("\(x.name) — \(L("sftp.reason." + x.reason.rawValue))")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.orange).lineLimit(1)
                }
            }
            if options.count > 1 {
                Picker(L("review.policy"), selection: Binding(get: { model.choice }, set: { model.choose($0) })) {
                    ForEach(options) { Text(L($0.key)).tag($0.id) }
                }.pickerStyle(.segmented).disabled(model.busy)
            }
            if let e = model.error { Text(e).foregroundStyle(.red).font(.system(size: 11)) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                if plan.isPermanent {      // overwriting on a server is permanent: Return does not confirm
                    Button(L("sftp.overwrite")) { confirm(plan) }.disabled(plan.steps.isEmpty || model.busy)
                } else {
                    Button(L("review.confirm")) { confirm(plan) }.keyboardShortcut(.defaultAction).disabled(plan.steps.isEmpty || model.busy)
                }
            }
        }.padding(16).frame(width: 560, height: 420)
    }
}
