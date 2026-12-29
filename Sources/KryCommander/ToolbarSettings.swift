import SwiftUI
import AppKit
import KryCommanderCore

/// Settings → Toolbar… (ADR 0015): list with drag reorder, + / −, and an editor for the selected button. Changes apply live.
struct ToolbarSettingsView: View {
    @State private var bar: ButtonBar
    @State private var selection: UUID?
    private let commands: [CommandSpec]
    let change: (ButtonBar) -> Void
    let close: () -> Void

    init(bar: ButtonBar, commands: [CommandSpec], select: UUID?, change: @escaping (ButtonBar) -> Void, close: @escaping () -> Void) {
        _bar = State(initialValue: bar); _selection = State(initialValue: select ?? bar.items.first?.id)
        self.commands = commands; self.change = change; self.close = close
    }

    private func title(_ i: ButtonBarItem) -> String {
        if !i.label.isEmpty { return i.label }
        switch i.action {
        case .command(let id): return commands.first { $0.id == id }.map { $0.title ?? L($0.titleKey) } ?? id
        case .open(let p, _): return (p as NSString).lastPathComponent
        }
    }
    private func commit(_ b: ButtonBar) { bar = b; change(b) }
    private var index: Int? { bar.items.firstIndex { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("toolbar.title")).font(.headline)
            HStack(alignment: .top, spacing: 12) {
                VStack {
                    List(selection: $selection) {
                        ForEach(bar.items) { i in
                            Label(title(i), systemImage: NSImage(systemSymbolName: i.symbol, accessibilityDescription: nil) == nil ? ButtonBar.fallbackSymbol : i.symbol)
                                .tag(i.id)
                        }
                        .onMove { from, to in var b = bar; b.move(fromOffsets: from, toOffset: to); commit(b) }
                    }.frame(height: 300)
                    HStack {
                        Button(L("toolbar.add")) {
                            let n = ButtonBarItem(symbol: "star", label: "", action: .command("refresh"))
                            var b = bar; b.add(n); commit(b); selection = n.id
                        }.disabled(bar.items.count >= ButtonBar.maxItems)
                        Button(L("toolbar.remove")) {
                            guard let s = selection else { return }
                            var b = bar; b.remove(id: s); commit(b); selection = b.items.first?.id
                        }.disabled(selection == nil)
                    }
                }.frame(width: 210)
                if let k = index { editor(k) } else { Spacer() }
            }
            SheetButtons(cancel: nil, primary: close, primaryTitle: L("settings.done"))
        }
        .sheetChrome(.m)
        .onExitCommand(perform: close)
    }

    private func editor(_ k: Int) -> some View {
        let item = bar.items[k]
        func set(_ edit: (inout ButtonBarItem) -> Void) {
            var i = item; edit(&i)
            guard let s = ButtonBar.sanitized(i) else { return }       // e.g. a relative path: ignored
            var b = bar; b.update(s); commit(b)
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("toolbar.symbol")).font(.subheadline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28)), count: 6), spacing: 4) {
                ForEach(ButtonBar.curatedSymbols, id: \.self) { n in
                    Button { set { $0.symbol = n } } label: { Image(systemName: n).frame(width: 24, height: 20) }
                        .buttonStyle(.bordered).tint(item.symbol == n ? Color(nsColor: Theme.accent) : nil)
                }
            }
            HStack {
                TextField(L("toolbar.symbolCustom"), text: Binding(get: { item.symbol }, set: { v in var i = item; i.symbol = v; var b = bar; b.items[k] = i; bar = b; change(b) }))
                Image(systemName: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) == nil ? ButtonBar.fallbackSymbol : item.symbol)
                    .frame(width: 24)
            }
            TextField(L("toolbar.label"), text: Binding(get: { item.label }, set: { v in set { $0.label = v } }))
            Text(L("toolbar.action")).font(.subheadline)
            Picker("", selection: Binding(get: { if case .command(let id) = item.action { return id } else { return "" } },
                                          set: { v in if !v.isEmpty { set { $0.action = .command(v) } } })) {
                if case .open(let p, let kind) = item.action { Text(L("toolbar.kind.\(kind.rawValue)") + ": " + (p as NSString).lastPathComponent).tag("") }
                ForEach(commands) { c in Text(c.title ?? L(c.titleKey)).tag(c.id) }
            }.labelsHidden()
            Button(L("toolbar.choose")) { choose(item) { a in set { $0.action = a } } }
            Spacer()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    /// App, file or folder. The kind is read here, on a user click, from the panel's own selection (never at launch or on a bar click).
    private func choose(_ item: ButtonBarItem, apply: @escaping (ButtonBarAction) -> Void) {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        apply(.open(path: u.path, kind: barKind(of: u)))
    }
}
