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

    private func symbol(_ d: SyncDirection) -> String {
        switch d { case .toRight: "→"; case .toLeft: "←"; case .equal: "="; case .skip: "⏸"; case .trash: "🗑" }
    }
    private func side(_ s: CompareSide?) -> String {
        guard let s else { return "—" }
        return s.kind == .directory ? L("sync.folder", s.items) : "\(formatBytes(s.size))  \(s.modified.formatted(date: .numeric, time: .shortened))"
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
                else { Button(L("sync.compare")) { model.compare() }.keyboardShortcut(.defaultAction) }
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
                List(res.visibleRows) { row in
                    HStack {
                        Text(row.relativePath).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(side(row.left)).frame(width: 190, alignment: .trailing)
                        Button(symbol(res.direction(of: row))) { model.cycle(row) }.buttonStyle(.plain).frame(width: 32)
                            .help(L("sync.cycle"))
                        Text(side(row.right)).frame(width: 190, alignment: .trailing)
                    }.font(.system(size: 12)).contentShape(Rectangle())
                        .onTapGesture(count: 2) { openDiff(row) }
                        .help(model.diffToolPresent ? "" : L("sync.diff.unavailable"))
                }
                HStack {
                    Spacer()
                    Button(L("sync.apply")) { apply(res) }.disabled(model.busy)
                }
            }
        }.padding(12).frame(minWidth: 860, minHeight: 520)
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
