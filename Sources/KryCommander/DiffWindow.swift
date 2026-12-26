import SwiftUI
import AppKit
import KryCommanderCore

/// State of one compare window. The diff, limits and the binary compare are Core (`FileCompare`, `TextDiff`); this loads off the
/// main thread, recomputes on "Ignore whitespace" and holds the current change.
@MainActor final class DiffModel: ObservableObject {
    enum Phase { case loading, text(DiffResult), binary(Int64?), tooLarge, notDownloaded, failed(String) }
    @Published var phase = Phase.loading
    @Published var ignoreWhitespace = false { didSet { load() } }
    @Published var current: Int?                      // index into `blocks`
    let left: URL, right: URL
    let fileMergePresent = FileManager.default.isExecutableFile(atPath: ExternalDiff.tool)
    private var task: Task<Void, Never>?

    init(left: URL, right: URL) { self.left = left; self.right = right; load() }

    func load() {
        task?.cancel(); phase = .loading; current = nil
        let (l, r, o) = (left, right, DiffOptions(ignoreWhitespace: ignoreWhitespace))
        task = Task {
            do {
                switch try await FileCompare.prepare(left: l, right: r, options: o, isPlaceholder: Cloud.isPlaceholder) {
                case .text(let d): phase = .text(d)
                case .binary(let b): phase = .binary(b)
                case .tooLarge: phase = .tooLarge
                case .notDownloaded: phase = .notDownloaded
                }
            } catch is CancellationError { /* superseded */ }
            catch let e as CoreError { phase = .failed(message(for: e)) }
            catch { phase = .failed(error.localizedDescription) }
        }
    }
    func cancel() { task?.cancel() }

    func step(_ forward: Bool) {
        guard case .text(let d) = phase, !d.blocks.isEmpty else { return }
        let row = current.map { d.blocks[$0] } ?? (forward ? -1 : Int.max)
        guard let target = forward ? d.next(after: row) : d.previous(before: row) else { return }   // no wrap
        current = d.blocks.firstIndex(of: target)
    }

    func openInFileMerge() {
        let argv = ExternalDiff.command(left: left, right: right)
        let p = Process(); p.executableURL = URL(fileURLWithPath: argv[0]); p.arguments = Array(argv.dropFirst())
        try? p.run()
    }
}

/// Read-only side-by-side diff (V14-AC-16, 17): one scroll view whose rows hold both cells, so the columns scroll together.
struct DiffView: View {
    @ObservedObject var model: DiffModel
    private static func counted(_ key: String, _ n: Int) -> String { L(Plural.key(key, n, locale: uiLocale), n) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(12)
            Divider()
            content
        }
        .frame(minWidth: 760, minHeight: 420)
    }

    private var toolbar: some View {
        HStack {
            Toggle(L("diff.ignoreWhitespace"), isOn: $model.ignoreWhitespace).toggleStyle(.checkbox)
            Button(L("diff.previous")) { model.step(false) }.keyboardShortcut(.upArrow, modifiers: .option)
            Button(L("diff.next")) { model.step(true) }.keyboardShortcut(.downArrow, modifiers: .option)
            if case .text(let d) = model.phase {
                Text(d.changeCount == 0 ? L("diff.noChanges") : Self.counted("diff.changes", d.changeCount)).foregroundStyle(.secondary)
                if d.lineEndingsDiffer { Text(L("diff.lineEndings")).foregroundStyle(.orange) }
            }
            Spacer()
            Button(L("diff.fileMerge")) { model.openInFileMerge() }
                .disabled(!model.fileMergePresent).help(model.fileMergePresent ? "" : L("sync.diff.unavailable"))
        }.font(.system(size: 12))
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .text(let d): textBody(d)
        case .binary(let b): note(b.map { L("diff.differAt", formatCount($0), String($0, radix: 16, uppercase: true)) } ?? L("diff.identical"))
        case .tooLarge: note(L("diff.tooLarge"))
        case .notDownloaded: note(L("diff.notDownloaded"))
        case .failed(let m): note(m)
        }
    }
    private func note(_ s: String) -> some View { Text(s).frame(maxWidth: .infinity, maxHeight: .infinity) }
    private func formatCount(_ n: Int64) -> String { n.formatted(.number.locale(uiLocale)) }

    private func textBody(_ d: DiffResult) -> some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical]) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(d.rows.enumerated()), id: \.offset) { i, row in
                        HStack(spacing: 0) {
                            cell(row.left.map { d.leftLines[$0 - 1] }, no: row.left, row: row, side: .left, other: row.right.map { d.rightLines[$0 - 1] })
                            Divider()
                            cell(row.right.map { d.rightLines[$0 - 1] }, no: row.right, row: row, side: .right, other: row.left.map { d.leftLines[$0 - 1] })
                        }
                        .overlay(alignment: .leading) { if let c = model.current, d.blocks[c] == i { Rectangle().fill(Color(nsColor: Theme.accent)).frame(width: 3) } }
                        .id(i)
                    }
                }
            }
            .onChange(of: model.current) { _, c in if let c { withAnimation { proxy.scrollTo(d.blocks[c], anchor: .center) } } }
        }
    }

    private enum Side { case left, right }

    private func cell(_ text: String?, no: Int?, row: DiffRow, side: Side, other: String?) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(no.map(String.init) ?? "").frame(width: 48, alignment: .trailing).foregroundStyle(.secondary)
            Text(styled(text, row: row, side: side, other: other)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.horizontal, 6)
        .background(background(row.kind, no: no, side: side))
    }

    private func background(_ k: DiffKind, no: Int?, side: Side) -> Color {
        guard no != nil else { return Color.secondary.opacity(0.08) }            // the empty cell of an insert / delete
        switch k {
        case .equal: return .clear
        case .changed: return .yellow.opacity(0.18)
        case .insert: return .green.opacity(0.2)
        case .delete: return .red.opacity(0.2)
        }
    }

    private func styled(_ text: String?, row: DiffRow, side: Side, other: String?) -> AttributedString {
        guard let text else { return AttributedString("") }
        var a = AttributedString(text.isEmpty ? " " : text)
        guard row.kind == .changed, let other else { return a }
        let r = side == .left ? TextDiff.inlineRanges(old: text, new: other).old : TextDiff.inlineRanges(old: other, new: text).new
        for x in r where x.upperBound <= text.count {
            let lo = a.index(a.startIndex, offsetByCharacters: x.lowerBound), hi = a.index(a.startIndex, offsetByCharacters: x.upperBound)
            a[lo..<hi].backgroundColor = (side == .left ? Color.red : Color.green).opacity(0.45)
        }
        return a
    }
}
