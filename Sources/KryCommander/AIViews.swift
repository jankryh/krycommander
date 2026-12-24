import SwiftUI
import KryCommanderCore

/// The answer of an Ask run. File ids the model mentioned are listed as clickable rows (reveal in the active pane).
struct AnswerView: View {
    let text: String
    let files: [AIFileRef]
    let reveal: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Text(text).textSelection(.enabled).font(.system(size: 13)).foregroundStyle(Color(nsColor: Theme.text))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !files.isEmpty {
                Divider()
                Text(L("ai.answer.files")).font(.system(size: 11)).foregroundStyle(Color(nsColor: Theme.muted))
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(files, id: \.id) { f in
                            Button { reveal(f.url) } label: {
                                Text(f.url.path).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(Color(nsColor: Theme.accent))
                            }.buttonStyle(.plain)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 120)
            }
        }
        .padding(14).frame(minWidth: 420, minHeight: 280)
        .background(Color(nsColor: Theme.paneBg))
    }
}

/// M4-AC-11. Groups New folders / Moves / Renames / Trash. Space toggles the focused row; Return runs only while the
/// Run button has the keyboard focus (so a stray Return can never start a batch); Escape closes and keeps the proposal.
struct ProposalReviewSheet: View {
    @State var review: ProposalReview
    let update: (ProposalReview) -> Void
    let run: ([ProposalStep]) -> Void
    let close: () -> Void
    @State private var cursor = 0
    @FocusState private var focus: Field?
    enum Field: Hashable { case list, run }

    init(initial: ProposalReview, update: @escaping (ProposalReview) -> Void,
         run: @escaping ([ProposalStep]) -> Void, close: @escaping () -> Void) {
        _review = State(initialValue: initial); self.update = update; self.run = run; self.close = close
    }

    private func line(_ r: ProposalReview.Row) -> String {
        let s = r.step
        let src = s.source?.lastPathComponent ?? ""
        switch s.kind {
        case .newFolder: return L("ai.row.newFolder", s.name ?? "", review.folderPath(of: s) ?? "")
        case .move: return L("ai.row.move", src, review.folderPath(of: s) ?? "")
        case .rename: return L("ai.row.rename", src, s.name ?? "")
        case .trash: return L("ai.row.trash", s.source?.path ?? "")
        }
    }

    private func toggle(_ id: Int) { review.toggle(id); update(review) }

    private func section(_ title: String, _ g: ProposalReview.Group) -> some View {
        let rows = review.rows(in: g)
        return Group {
            if !rows.isEmpty {
                Text(title + " (\(rows.count))").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(g == .trash ? Color.orange : Color(nsColor: Theme.muted)).padding(.top, 6)
                ForEach(rows) { r in
                    HStack(spacing: 6) {
                        Image(systemName: r.checked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(r.enabled ? Color(nsColor: Theme.accent) : Color(nsColor: Theme.disabled))
                        Text(line(r)).font(.system(size: 12, design: .monospaced)).lineLimit(2).truncationMode(.middle)
                            .foregroundStyle(r.enabled ? Color(nsColor: Theme.text) : Color(nsColor: Theme.disabled))
                        if g == .trash { Text(L("ai.row.trashMark")).font(.system(size: 10, weight: .bold)).foregroundStyle(.orange) }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2).padding(.horizontal, 4).contentShape(Rectangle())
                    .background(order.firstIndex(of: r.id) == cursor ? Color(nsColor: Theme.accent).opacity(0.25) : Color.clear)
                    .onTapGesture { cursor = order.firstIndex(of: r.id) ?? cursor; toggle(r.id) }
                }
            }
        }
    }

    /// Display order = group order; the cursor walks this list.
    private var order: [Int] {
        [ProposalReview.Group.newFolders, .moves, .renames, .trash].flatMap { review.rows(in: $0).map(\.id) }
    }
    private var chosen: Int { review.selectedSteps().count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("ai.proposalReady", review.rows.count)).font(.headline)
            Text(L("ai.review.hint")).font(.system(size: 11)).foregroundStyle(Color(nsColor: Theme.muted))
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    section(L("ai.group.newFolders"), .newFolders); section(L("ai.group.moves"), .moves)
                    section(L("ai.group.renames"), .renames); section(L("ai.group.trash"), .trash)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .focusable().focused($focus, equals: .list)
            .onKeyPress(.space) { if order.indices.contains(cursor) { toggle(order[cursor]) }; return .handled }
            .onKeyPress(.downArrow) { cursor = min(cursor + 1, max(order.count - 1, 0)); return .handled }
            .onKeyPress(.upArrow) { cursor = max(cursor - 1, 0); return .handled }
            .onKeyPress(.escape) { close(); return .handled }
            .onKeyPress(.return) { .handled }                       // Return in the list never runs anything
            HStack {
                Text(L("ai.review.selected", chosen)).font(.system(size: 11)).foregroundStyle(Color(nsColor: Theme.secondary))
                Spacer()
                Button(L("ai.review.close"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(L("ai.review.run", chosen)) { run(review.selectedSteps()) }
                    .focused($focus, equals: .run).disabled(chosen == 0)
                    .onKeyPress(.return) { if chosen > 0 { run(review.selectedSteps()) }; return .handled }
            }
        }
        .padding(16).frame(width: 680, height: 460)
        .background(Color(nsColor: Theme.paneBg))
        .onAppear { focus = .list }
    }
}

/// Shows every step of a batch undo before anything runs (same rule as the single undo).
struct UndoBatchSheet: View {
    let plans: [UndoPlan]
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("ai.undoBatch.title")).font(.headline)
            Text(L("ai.undoBatch.steps", plans.count, plans.reduce(0) { $0 + $1.steps.count })).foregroundStyle(.secondary)
            List(Array(plans.flatMap(\.steps).enumerated()), id: \.offset) { _, s in
                Text(UndoSheet.describe(s)).font(.system(size: 12, design: .monospaced)).lineLimit(2)
            }.frame(minHeight: 120)
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("ai.undoBatch.confirm"), action: confirm).keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 600, height: 380)
    }
}
