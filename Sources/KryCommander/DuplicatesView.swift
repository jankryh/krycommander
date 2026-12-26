import SwiftUI
import AppKit
import KryCommanderCore

/// Duplicates mode of the search window (V15-AC-30). Core (`DuplicateFinder`, `DuplicateGroups`) decides everything: grouping, the
/// "mark all but" rule, the refusal to empty a group and the Trash plan. This only lists, marks and hands the plan to the review sheet.
@MainActor final class ScanProgress: ObservableObject {
    @Published var value = DuplicateProgress()
}

final class StopFlag: @unchecked Sendable {      // lock-guarded
    private let lock = NSLock(); private var flag = false
    var stopped: Bool { lock.withLock { flag } }
    func stop() { lock.withLock { flag = true } }
}

struct DuplicatesView: View {
    let root: URL
    let showHidden: Bool
    let reveal: (URL) -> Void
    let review: (OperationPlan) -> Void
    let back: () -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var recursive = true
    @State private var sameName = false
    @State private var result: DuplicateScanResult?
    @State private var marked: Set<URL> = []
    @StateObject private var progress = ScanProgress()
    @State private var running = false
    @State private var task: Task<Void, Never>?
    @State private var cursor = 0
    @State private var error: String?
    private let planner = Planner(canClone: volumeSupportsFileCloning)

    private struct Row: Identifiable { let id: URL; let file: DuplicateFile; let header: DuplicateGroup?; let index: Int }
    private var rows: [Row] {
        var n = 0
        return (result?.groups.groups ?? []).flatMap { g in
            g.files.enumerated().map { i, f in defer { n += 1 }; return Row(id: f.url, file: f, header: i == 0 ? g : nil, index: n) }
        }
    }
    private func counted(_ key: String, _ n: Int) -> String { L(Plural.key(key, n, locale: uiLocale), n) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("dupes.title", root.path)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(L("dupes.back"), action: back).buttonStyle(.link)
            }
            TextField(L("search.placeholder"), text: $query).textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced)).onSubmit { start() }
            HStack {
                Toggle(L("search.subfolders"), isOn: $recursive)
                Toggle(L("dupes.sameName"), isOn: $sameName)
                Spacer()
                if running { Button(L("dupes.cancel")) { task?.cancel() } } else { Button(L("dupes.scan")) { start() }.keyboardShortcut(.defaultAction) }
            }.toggleStyle(.checkbox).font(.system(size: 11))
            List(rows) { r in rowView(r).contentShape(Rectangle()).onTapGesture(count: 2) { reveal(r.id) }.onTapGesture { toggle(r.id) } }
                .listStyle(.plain)
            HStack {
                Button(L("dupes.markNewest")) { mark(.newest) }.disabled(result == nil)
                Button(L("dupes.markOldest")) { mark(.oldest) }.disabled(result == nil)
                Button(L("dupes.clear")) { marked = [] }.disabled(marked.isEmpty)
                Spacer()
                Button(L("dupes.trash")) { trash() }.disabled(marked.isEmpty)
            }
            Text(error ?? statusLine).font(.system(size: 11)).foregroundStyle(error == nil ? Color.secondary : Color.red).lineLimit(2)
        }
        .padding(14).frame(width: 720, height: 480)
        .onKeyPress(.space) { if rows.indices.contains(cursor) { toggle(rows[cursor].id) }; return .handled }
        .onKeyPress(.downArrow) { cursor = min(cursor + 1, max(rows.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { cursor = max(cursor - 1, 0); return .handled }
        .onKeyPress(.return) { if rows.indices.contains(cursor) { reveal(rows[cursor].id) }; return .handled }
        .onKeyPress(.escape) { task?.cancel(); close(); return .handled }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private func rowView(_ r: Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let g = r.header {
                Text(L("dupes.group", counted("search.files", g.files.count), formatBytes(g.size), formatBytes(g.reclaimable)))
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(Color(nsColor: Theme.accent)).padding(.top, 4)
            }
            HStack(spacing: 8) {
                Image(systemName: marked.contains(r.id) ? "checkmark.square.fill" : "square")
                Text(relative(r.id)).lineLimit(1).truncationMode(.head)
                Spacer()
                Text(formatDate(r.file.modified)).foregroundStyle(.secondary)
            }.font(.system(size: 12, design: .monospaced))
        }
        .listRowBackground(r.index == cursor ? Color(nsColor: Theme.accent).opacity(0.25) : Color.clear)
    }

    private var statusLine: String {
        if running { return L("dupes.running", counted("search.files", progress.value.filesWalked), formatBytes(progress.value.bytesHashed), formatBytes(progress.value.bytesTotal)) }
        guard let r = result else { return L("dupes.hint") }
        var s = L("dupes.status", counted("dupes.groups", r.groups.groups.count), formatBytes(r.groups.reclaimable),
                  counted("search.skipped", r.skipped), formatBytes(r.groups.reclaimable(marked: marked)))
        if r.truncated { s += " · " + L("dupes.limit") }
        return s
    }

    private func relative(_ u: URL) -> String { u.path.hasPrefix(root.path + "/") ? String(u.path.dropFirst(root.path.count + 1)) : u.path }
    private func toggle(_ u: URL) { if marked.contains(u) { marked.remove(u) } else { marked.insert(u) } }

    private func mark(_ keep: DuplicateKeep) {
        guard let g = result?.groups else { return }
        do { marked = try g.markAllBut(keep); error = nil } catch { self.error = message(for: error) }
    }

    /// Core refuses a selection that empties a group (the message names it); otherwise the plan goes through the normal review sheet.
    private func trash() {
        guard let g = result?.groups else { return }
        let m = marked, pl = planner
        Task {      // the plan stats every marked file: off the main thread, the review sheet opens back here
            let out = await Task.detached(priority: .userInitiated) { Result { try g.trashPlan(marked: m, planner: pl) } }.value
            switch out { case .success(let plan): close(); review(plan); case .failure(let e): error = (e as? CoreError).map(message(for:)) ?? e.localizedDescription }
        }
    }

    private func start() {
        task?.cancel()
        result = nil; marked = []; error = nil; progress.value = DuplicateProgress(); running = true; cursor = 0
        var spec = DuplicateSpec()
        spec.nameFilter = query; spec.recursive = recursive; spec.sameName = sameName; spec.includeHidden = showHidden
        let r = root, sink = progress, stop = StopFlag(), frozen = spec
        let report: @Sendable (DuplicateProgress) -> Void = { p in Task { @MainActor in sink.value = p } }
        task = Task {
            let out = await withTaskCancellationHandler {
                await Task.detached(priority: .utility) { () -> Result<DuplicateScanResult, any Error> in
                    Result { try DuplicateFinder.scan(root: r, spec: frozen, provider: CryptoKitDigestProvider(), isPlaceholder: Cloud.isPlaceholder,
                                                      shouldStop: { stop.stopped }, progress: report) }
                }.value
            } onCancel: { stop.stop() }       // a detached task does not inherit the cancel: the flag carries it
            if Task.isCancelled { running = false; return }
            switch out { case .success(let s): result = s; case .failure(let e): error = (e as? CoreError).map(message(for:)) ?? e.localizedDescription }
            running = false
        }
    }
}
