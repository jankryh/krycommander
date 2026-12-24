import SwiftUI
import AppKit
import KryCommanderCore

/// Compare & Sync window (V13-AC-50). The compare, the directions and the plans are Core (`FolderCompare`, `CompareResult`,
/// `SyncPlanner`); this only holds the options and shows the rows. Apply hands the reviewed plans back to the main window.
@MainActor final class SyncModel: ObservableObject {
    @Published var options = CompareOptions()
    @Published var mode = SyncMode.updateBoth
    @Published var show = CompareShow.changes
    @Published var result: CompareResult?
    @Published var busy = false
    @Published var error: String?
    /// Checked once: without FileMerge the double-click does nothing and the tooltip says why.
    let diffToolPresent = FileManager.default.isExecutableFile(atPath: ExternalDiff.tool)
    let left: URL, right: URL
    private var task: Task<Void, Never>?
    init(left: URL, right: URL) { self.left = left; self.right = right }

    func compare() {
        busy = true; error = nil
        let (l, r, o) = (left, right, options)
        task = Task {
            do {
                var res = try await FolderCompare.compare(left: l, right: r, options: o)   // off the main thread: it is not MainActor
                res.setMode(mode); res.show = show
                result = res
            } catch is CancellationError { /* Cancel pressed: no rows */ }
            catch let e as CoreError { self.error = message(for: e) }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func cancel() { task?.cancel() }
    func setMode(_ m: SyncMode) { mode = m; result?.setMode(m) }
    func setShow(_ s: CompareShow) { show = s; result?.show = s }

    /// Clicking the arrow cycles through the directions Core allows for this row.
    func cycle(_ row: CompareRow) {
        guard var res = result else { return }
        let allowed = SyncPlanner.allowedDirections(row, mode: mode)
        guard let i = allowed.firstIndex(of: res.direction(of: row)) else { return }
        try? res.setDirection(allowed[(i + 1) % allowed.count], for: row.id)
        result = res
    }
}

struct SyncView: View {
    @ObservedObject var model: SyncModel
    let apply: (CompareResult) -> Void
    let openDiff: (CompareRow) -> Void

    private static let nameMin: CGFloat = 200, sideW: CGFloat = 170, arrowW: CGFloat = 32, statusW: CGFloat = 90

    private func symbol(_ d: SyncDirection) -> String {
        switch d { case .toRight: "→"; case .toLeft: "←"; case .equal: "="; case .skip: "⏸"; case .trash: "🗑" }
    }
    /// Folders carry subtree totals from the compare (counted off the main thread, symlinks not followed); "—" = no such side.
    private func side(_ s: CompareSide?) -> String {
        guard let s else { return "—" }
        if s.kind == .directory { return s.items == 0 ? L("sync.folder.empty") : L("sync.folder", count("sync.files", s.items)) }
        return "\(formatBytes(s.size))  \(formatDate(s.modified))"
    }
    private func status(_ s: CompareStatus) -> (String, Color) {
        switch s {
        case .equal: (L("sync.status.equal"), .secondary)
        case .different: (L("sync.status.different"), .orange)
        case .leftOnly: (L("sync.status.leftOnly"), .blue)
        case .rightOnly: (L("sync.status.rightOnly"), .green)
        case .typeConflict: (L("sync.status.conflict"), .red)
        }
    }
    private static let czech = uiLocale.language.languageCode?.identifier == "cs"
    /// "4 files" / "4 soubory": key + .one/.few/.many from Core's PluralForm.
    private func count(_ key: String, _ n: Int) -> String {
        let f = PluralForm.of(n, czech: Self.czech)
        return L(key + (f == .one ? ".one" : f == .few ? ".few" : ".many"), n)
    }
    private func applyTitle(_ n: Int) -> String { count("sync.apply", n) }
    private func counts(_ t: SyncSummary.Totals) -> String {
        ([count("sync.files", t.files)] + (t.folders > 0 ? [count("sync.folders", t.folders)] : [])).joined(separator: ", ")
    }
    private func summaryLine(_ s: SyncSummary) -> String {
        var parts: [String] = []
        if s.toRight.rows > 0 { parts.append(L("sync.summary.toRight", counts(s.toRight), formatBytes(s.toRight.bytes))) }
        if s.toLeft.rows > 0 { parts.append(L("sync.summary.toLeft", counts(s.toLeft), formatBytes(s.toLeft.bytes))) }
        if s.trash.rows > 0 { parts.append(L("sync.summary.trash", counts(s.trash), formatBytes(s.trash.bytes))) }
        return parts.isEmpty ? L("sync.summary.none") : parts.joined(separator: "  ·  ")
    }

    private var headers: some View {
        HStack {
            Text(L("sync.col.name")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L("sync.col.left")).frame(width: Self.sideW, alignment: .leading)
            Text("⇄").frame(width: Self.arrowW)
            Text(L("sync.col.right")).frame(width: Self.sideW, alignment: .leading)
            Text(L("sync.col.status")).frame(width: Self.statusW, alignment: .leading)
        }.font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(model.left.path)  ⇄  \(model.right.path)").font(.caption).lineLimit(1).truncationMode(.middle)
            HStack {
                Toggle(L("sync.subfolders"), isOn: $model.options.recursive)
                Toggle(L("sync.content"), isOn: $model.options.byContent)
                Toggle(L("sync.ignoreDate"), isOn: $model.options.ignoreDate).disabled(model.options.byContent)
                Toggle(L("sync.hidden"), isOn: $model.options.includeHidden)
                TextField(L("sync.filter"), text: $model.options.filter).textFieldStyle(.roundedBorder).frame(width: 160)
                if model.busy { Button(L("sync.cancel")) { model.cancel() } }
                else if model.result == nil { Button(L("sync.compare")) { model.compare() }.keyboardShortcut(.defaultAction) }
                else { Button(L("sync.compare")) { model.compare() } }
            }
            HStack {
                Picker(L("sync.mode"), selection: Binding(get: { model.mode }, set: model.setMode)) {
                    Text(L("sync.mode.updateBoth")).tag(SyncMode.updateBoth)
                    Text(L("sync.mode.mirrorLR")).tag(SyncMode.mirrorLeftToRight)
                    Text(L("sync.mode.mirrorRL")).tag(SyncMode.mirrorRightToLeft)
                }.frame(width: 360)
                ForEach([(L("sync.show.equal"), CompareShow.equal), (L("sync.show.different"), .different),
                         (L("sync.show.leftOnly"), .leftOnly), (L("sync.show.rightOnly"), .rightOnly)], id: \.1.rawValue) { title, flag in
                    Toggle(title, isOn: Binding(get: { model.show.contains(flag) },
                                                set: { on in var s = model.show; if on { s.insert(flag) } else { s.remove(flag) }; model.setShow(s) }))
                }
            }
            if model.busy { ProgressView().controlSize(.small) }
            if let e = model.error { Text(e).foregroundStyle(.red) }
            if let res = model.result {
                headers
                List(res.visibleRows) { row in
                    let st = status(row.status)
                    HStack {
                        Text(row.relativePath).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text(side(row.left)).frame(width: Self.sideW, alignment: .leading)
                        Button(symbol(res.direction(of: row))) { model.cycle(row) }.buttonStyle(.plain).frame(width: Self.arrowW)
                            .help(L("sync.cycle"))
                        Text(side(row.right)).frame(width: Self.sideW, alignment: .leading)
                        Text(st.0).foregroundStyle(st.1).frame(width: Self.statusW, alignment: .leading)
                    }.font(.system(size: 12)).contentShape(Rectangle())
                        .onTapGesture(count: 2) { openDiff(row) }
                        .help(model.diffToolPresent ? "" : L("sync.diff.unavailable"))
                }
                let sum = SyncPlanner.summary(res)   // same visible rows and directions the plan is built from
                HStack {
                    Text(summaryLine(sum)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(applyTitle(sum.changes)) { apply(res) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(model.busy || sum.changes == 0)
                }
            } else if !model.busy {
                Text(L("sync.empty")).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
            }
            Spacer(minLength: 0)
        }.padding(12).frame(minWidth: 860, minHeight: 520, alignment: .top)
    }
}

/// Review of a whole sync: one line per plan, one confirmation, one queue job (V13-AC-50).
struct SyncReviewSheet: View {
    let plans: [OperationPlan]
    let confirm: () -> Void
    let cancel: () -> Void

    private func title(_ i: Int, _ p: OperationPlan) -> String {
        p.kind == .trash ? L("sync.review.trash") : (p.destinationFolder.map { L("sync.review.copyTo", $0.lastPathComponent) } ?? "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("sync.review.title")).font(.headline)
            ForEach(Array(plans.enumerated()), id: \.offset) { i, p in
                Text("\(title(i, p)): \(L("review.totals", p.totals.items, formatBytes(p.totals.bytes)))")
                List(p.topLevel, id: \.source) { Text($0.source.path).font(.system(size: 11)).lineLimit(1) }.frame(height: 90)
                if p.newerReplacedCount > 0 { Text(L("review.warnNewer", p.newerReplacedCount)).foregroundStyle(.orange) }
            }
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("review.confirm"), action: confirm).keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 560)
    }
}
