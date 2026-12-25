import SwiftUI
import KryCommanderCore

/// Cmd+Shift+P: filter commands, Return runs the selected row, `/name args` runs that command directly.
/// All matching and parsing is Core (`CommandRegistry`, `SlashParser`); this view only renders.
struct PaletteView: View {
    let registry: CommandRegistry
    let chords: ShortcutMap
    let run: (CommandSpec, String) -> Void
    let ask: (String) -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    private var slash: SlashCommand? { SlashParser.parse(query) }
    private var matches: [CommandSpec] { registry.match(slash?.name ?? query, title: { L($0.titleKey) }) }
    /// Free text (not a `/command`) adds an "Ask AI" row after the command matches (M4-AC-10).
    private var askText: String? {
        let t = query.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || slash != nil ? nil : t
    }
    private var rowCount: Int { matches.count + (askText == nil ? 0 : 1) }

    var body: some View {
        VStack(spacing: 0) {
            TextField(L("palette.placeholder"), text: $query)
                .textFieldStyle(.plain).font(.system(size: 14, design: .monospaced))
                .padding(10).focused($focused)
                .onSubmit(submit)
                .onKeyPress(.downArrow) { selected = min(selected + 1, max(rowCount - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                .onKeyPress(.escape) { close(); return .handled }
                .onChange(of: query) { selected = 0 }
            Divider()
            if rowCount == 0 {
                Text(L("palette.empty")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(Array(matches.enumerated()), id: \.element.id) { i, c in
                        HStack {
                            Text(c.title ?? L(c.titleKey))
                            Text("/" + c.slash).foregroundStyle(.secondary)
                            Spacer()
                            Text(chords.chord(for: c.id)?.description ?? "").foregroundStyle(.secondary)
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 2).contentShape(Rectangle())
                        .listRowBackground(i == selected ? Color(nsColor: Theme.accent).opacity(0.25) : Color.clear)
                        .onTapGesture { run(c, slash?.argument ?? "") }
                        .id(c.id)
                    }
                    .listStyle(.plain)
                    .onChange(of: selected) { if matches.indices.contains(selected) { proxy.scrollTo(matches[selected].id) } }
                }
                if let t = askText {
                    Divider()
                    HStack {
                        Image(systemName: "sparkles")
                        Text(L("palette.ask", t)).lineLimit(1)
                        Spacer()
                        Text("↩").foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12, design: .monospaced)).padding(8).contentShape(Rectangle())
                    .background(selected == matches.count ? Color(nsColor: Theme.accent).opacity(0.25) : Color.clear)
                    .onTapGesture { ask(t) }
                }
            }
        }
        .frame(width: 560, height: 380)
        .background(Color(nsColor: Theme.paneBg))
        .onAppear { focused = true }
    }

    private func submit() {
        if let s = slash, let spec = registry.spec(slash: s.name) { run(spec, s.argument) }
        else if let t = askText, selected >= matches.count { ask(t) }
        else if matches.indices.contains(selected) { run(matches[selected], "") }
    }
}
