import SwiftUI
import KryCommanderCore

/// Cmd+Shift+F: recursive filename search. Core streams hits (`FilenameSearch`); this only lists them.
struct SearchSheet: View {
    let root: URL
    let reveal: (URL) -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var running = false
    @State private var task: Task<Void, Never>?
    @State private var selected = 0
    @State private var truncated = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("search.title", root.path)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            TextField(L("search.placeholder"), text: $query).textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced)).focused($focused)
                .onSubmit { if hits.indices.contains(selected) { reveal(hits[selected].url) } }
                .onKeyPress(.downArrow) { selected = min(selected + 1, max(hits.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                .onKeyPress(.escape) { task?.cancel(); close(); return .handled }
                .onChange(of: query) { start() }
            List(Array(hits.enumerated()), id: \.offset) { i, h in
                Text(relative(h.url)).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                    .listRowBackground(i == selected ? Color(nsColor: Theme.accent).opacity(0.25) : Color.clear)
                    .contentShape(Rectangle()).onTapGesture { reveal(h.url) }
            }.listStyle(.plain)
            Text(running ? L("search.running", hits.count) : truncated ? L("search.truncated", hits.count) : L("search.count", hits.count))
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(14).frame(width: 640, height: 440)
        .onAppear { focused = true }
        .onDisappear { task?.cancel() }
    }

    private func relative(_ u: URL) -> String { u.path.hasPrefix(root.path + "/") ? String(u.path.dropFirst(root.path.count + 1)) : u.path }

    private func start() {
        task?.cancel(); hits = []; selected = 0
        guard !query.isEmpty else { running = false; return }
        truncated = false
        running = true
        let q = query, r = root
        task = Task {
            do {
                for try await e in FilenameSearch.search(root: r, query: q) {        // results appear while searching
                    switch e { case .hit(let h): hits.append(h); case .truncated: truncated = true }
                }
            } catch {}
            if !Task.isCancelled { running = false }
        }
    }
}
