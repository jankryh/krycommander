import SwiftUI
import KryCommanderCore

/// Review for ZIP create / extract / insert plans (M2-AC-18, M2-AC-28). Plans come from Core `ZipPlanner`; nothing is edited here.
/// For insert the policy picker asks Core for a new plan (skip / replace all / keep both).
struct ZipReviewSheet: View {
    @State var plan: ZipPlan
    let replan: ((ConflictPolicy) -> ZipPlan?)?
    var replanFormat: ((ArchiveFormat) throws(CoreError) -> ZipPlan)? = nil
    @State private var formatError: String?
    let confirm: (ZipPlan) -> Void
    let cancel: () -> Void

    private var title: String {
        switch plan.kind { case .create: L("zip.create"); case .extract: L("zip.extract"); case .insert: L("zip.insert") }
    }

    private static func name(_ f: ArchiveFormat) -> String { f == .zip ? "ZIP" : f == .sevenZip ? "7z" : f.fileExtension }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text("\(plan.kind == .insert ? L("zip.archive") : L("review.destination")): \(plan.kind == .insert ? plan.archive.path : plan.destination.path)")
                .lineLimit(2)
            if plan.kind == .create, let replanFormat {
                Picker(L("zip.format"), selection: Binding(get: { plan.format }, set: { f in
                    do throws(CoreError) { plan = try replanFormat(f); formatError = nil }
                    catch { formatError = error == .unsupported("sources in different folders") ? L("zip.err.differentFolders") : message(for: error) }
                })) {
                    ForEach(ArchiveFormat.creatable, id: \.self) { Text(Self.name($0)).tag($0) }
                }.pickerStyle(.segmented)
            }
            if let formatError { Text(formatError).foregroundStyle(.red).font(.system(size: 11)) }
            if plan.kind == .create { Text(L("zip.newName", plan.archive.lastPathComponent)) }
            List(plan.operation.topLevel, id: \.group) { n in
                let skipped = n.resolution == .skip
                Text("\(n.source.lastPathComponent) → \(n.destination.lastPathComponent)\(skipped ? "  (\(L("review.policy.skip")))" : "")")
                    .font(.system(size: 12, design: .monospaced)).lineLimit(1).foregroundStyle(skipped ? .secondary : .primary)
            }.frame(minHeight: 100)
            if !plan.skipped.isEmpty {
                Text(L("zip.excluded", plan.skipped.count)).bold()
                ForEach(plan.skipped, id: \.name) { s in
                    Text("\(s.name) — \(s.reason == .unsafe ? L("zip.reason.unsafe") : L("zip.reason.encrypted"))")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.orange).lineLimit(1)
                }
            }
            if plan.kind == .insert, let replan {
                Picker(L("review.policy"), selection: Binding(get: { plan.operation.policy }, set: { if let p = replan($0) { plan = p } })) {
                    Text(L("review.policy.skip")).tag(ConflictPolicy.skip)
                    Text(L("review.policy.replaceAll")).tag(ConflictPolicy.replaceAll)
                    Text(L("review.policy.keepBoth")).tag(ConflictPolicy.keepBoth)
                }
                Text(L("zip.insert.note")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("review.confirm")) { confirm(plan) }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 560, height: 420)
    }
}
