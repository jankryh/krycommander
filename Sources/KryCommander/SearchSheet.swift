import SwiftUI
import AppKit
import KryCommanderCore

/// One result row of the content search.
struct ContentRow: Identifiable { let id = UUID(); let hit: ContentHit }

/// ⇧⌘F (names) / ⌥⌘F (names + content, text field focused): one window. Core (`FilenameSearch`, `ContentSearch`) walks and
/// greps off the main thread; this only lists the streamed events.
struct SearchSheet: View {
    let root: URL
    let focusText: Bool
    let reveal: (URL) -> Void
    let openEditor: (URL, Int) -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var text = ""
    @State private var regex = false
    @State private var caseSensitive = false
    @State private var wholeWord = false
    @State private var recursive = true
    @State private var hits: [SearchHit] = []
    @State private var rows: [ContentRow] = []
    @State private var running = false
    @State private var task: Task<Void, Never>?
    @State private var debounce: Task<Void, Never>?
    @State private var selected = 0
    @State private var truncated = false
    @State private var searched = 0
    @State private var skipped = 0
    @State private var error: String?
    @FocusState private var focus: Field?
    private enum Field { case name, text }
    private var contentMode: Bool { !text.isEmpty }
    private var count: Int { contentMode ? rows.count : hits.count }
    private let f4 = KeyEquivalent(Character(UnicodeScalar(NSF4FunctionKey)!))

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("search.title", root.path)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            keys(TextField(L("search.placeholder"), text: $query).focused($focus, equals: .name)).onChange(of: query) { restart() }
            keys(TextField(L("search.text.placeholder"), text: $text).focused($focus, equals: .text)).onChange(of: text) { restart() }
            HStack {
                Toggle(L("search.regex"), isOn: $regex); Toggle(L("search.case"), isOn: $caseSensitive)
                Toggle(L("search.word"), isOn: $wholeWord); Toggle(L("search.subfolders"), isOn: $recursive)
            }.toggleStyle(.checkbox).font(.system(size: 11)).onChange(of: [regex, caseSensitive, wholeWord, recursive]) { restart() }
            List(0..<count, id: \.self) { i in rowView(i).contentShape(Rectangle()).onTapGesture { selected = i; open(i) } }
                .listStyle(.plain)
            Text(error ?? statusLine).font(.system(size: 11)).foregroundStyle(error == nil ? Color.secondary : Color.red)
        }
        .padding(14).frame(width: 720, height: 480)
        .onAppear { focus = focusText ? .text : .name }
        .onDisappear { task?.cancel(); debounce?.cancel() }
    }

    /// Keys shared by both fields: arrows move, Return reveals, ⌘E / F4 edit, Esc cancels and closes.
    private func keys<V: View>(_ field: V) -> some View {
        field.textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
            .onKeyPress(.downArrow) { selected = min(selected + 1, max(count - 1, 0)); return .handled }
            .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
            .onKeyPress(.return) { open(selected); return .handled }
            .onKeyPress(.escape) { task?.cancel(); close(); return .handled }
            .onKeyPress(keys: ["e"], phases: .down) { p in
                guard p.modifiers.contains(.command) else { return .ignored }
                edit(selected); return .handled
            }
            .onKeyPress(keys: [f4], phases: .down) { _ in edit(selected); return .handled }
    }

    @ViewBuilder private func rowView(_ i: Int) -> some View {
        Group {
            if contentMode, rows.indices.contains(i) {
                let h = rows[i].hit
                HStack(spacing: 8) {
                    Text("\(relative(h.url)):\(h.line)").frame(width: 260, alignment: .leading).lineLimit(1).truncationMode(.head)
                    Text(highlighted(h)).lineLimit(1)
                }
            } else if hits.indices.contains(i) { Text(relative(hits[i].url)).lineLimit(1) }
        }
        .font(.system(size: 12, design: .monospaced))
        .listRowBackground(i == selected ? Color(nsColor: Theme.accent).opacity(0.25) : Color.clear)
    }

    private func highlighted(_ h: ContentHit) -> AttributedString {
        var a = AttributedString(h.snippet)
        let n = h.snippet.count
        for r in h.ranges where r.upperBound <= n {
            let lo = a.index(a.startIndex, offsetByCharacters: r.lowerBound), hi = a.index(a.startIndex, offsetByCharacters: r.upperBound)
            a[lo..<hi].backgroundColor = Color(nsColor: Theme.accent).opacity(0.45)
        }
        return a
    }

    private func counted(_ key: String, _ n: Int) -> String { L(Plural.key(key, n, locale: uiLocale), n) }
    private var statusLine: String {
        guard contentMode else {
            return running ? L("search.running", hits.count) : truncated ? L("search.truncated", hits.count) : L("search.count", hits.count)
        }
        let line = L("search.text.status", counted("search.files", searched), counted("search.matches", rows.count), counted("search.skipped", skipped))
        return (running ? L("search.running.prefix") + " " : "") + line + (truncated ? " · " + L("search.text.limit") : "")
    }

    private func relative(_ u: URL) -> String { u.path.hasPrefix(root.path + "/") ? String(u.path.dropFirst(root.path.count + 1)) : u.path }
    private func open(_ i: Int) {
        if contentMode, rows.indices.contains(i) { reveal(rows[i].hit.url) } else if !contentMode, hits.indices.contains(i) { reveal(hits[i].url) }
    }
    private func edit(_ i: Int) { if contentMode, rows.indices.contains(i) { openEditor(rows[i].hit.url, rows[i].hit.line) } }

    private func restart() {
        debounce?.cancel()
        debounce = Task { try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { start() } }   // typing restarts after 300 ms
    }

    private func start() {
        task?.cancel(); hits = []; rows = []; selected = 0; truncated = false; searched = 0; skipped = 0; error = nil
        guard !query.isEmpty || !text.isEmpty else { running = false; return }
        running = true
        let q = query, r = root
        if text.isEmpty {
            task = Task {
                do { for try await e in FilenameSearch.search(root: r, query: q) {        // results appear while searching
                    switch e { case .hit(let h): hits.append(h); case .truncated: truncated = true }
                } } catch {}
                if !Task.isCancelled { running = false }
            }
            return
        }
        var spec = ContentSearchSpec(text: text)
        spec.regex = regex; spec.caseSensitive = caseSensitive; spec.wholeWord = wholeWord; spec.recursive = recursive; spec.nameFilter = q
        do { _ = try ContentSearch.compile(spec) } catch { self.error = message(for: error); running = false; return }
        task = Task {
            do { for try await e in ContentSearch.search(root: r, spec: spec, isPlaceholder: Self.isPlaceholder) {
                switch e {
                case .hit(let h): rows.append(ContentRow(hit: h))
                case .skipped: skipped += 1
                case .finished(let s, _): searched = s
                case .truncated: truncated = true
                }
            } } catch {}
            if !Task.isCancelled { running = false }
        }
    }

    /// An iCloud file that is not downloaded is never opened (ADR 0013); part D replaces this with `CloudState`.
    nonisolated static let isPlaceholder: @Sendable (URL) -> Bool = { url in   // pure; called off the main actor (checksums)
        let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        return v?.isUbiquitousItem == true && (v?.ubiquitousItemDownloadingStatus.map { $0 != .current } ?? false)
    }
}
