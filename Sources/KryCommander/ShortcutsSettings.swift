import SwiftUI
import AppKit
import KryCommanderCore

/// Captures one key chord. Only reads key events; every rule (reserved, conflicts) is Core's `ShortcutMap`.
struct ChordRecorder: NSViewRepresentable {
    let onChord: (KeyChord) -> Void
    let onCancel: () -> Void

    final class RecorderView: NSView {
        var onChord: ((KeyChord) -> Void)?, onCancel: (() -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() { DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) } }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty { onCancel?(); return }
            if let c = KeyChord(event: event) { onChord?(c) } else { NSSound.beep() }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool { keyDown(with: event); return true }   // ⌘ chords too
    }
    func makeNSView(context: Context) -> RecorderView { let v = RecorderView(); v.onChord = onChord; v.onCancel = onCancel; return v }
    func updateNSView(_ v: RecorderView, context: Context) { v.onChord = onChord; v.onCancel = onCancel }
}

/// Settings → Shortcuts (V14-AC-25): every registry command with its chord; rebind, replace on conflict, reset.
struct ShortcutsView: View {
    @State private var map: ShortcutMap
    private let specs: [CommandSpec]
    let save: ([String: String]) -> Void
    let close: () -> Void
    @State private var recording: String?
    @State private var pending: (id: String, chord: KeyChord, other: String)?
    @State private var note: String?

    init(commands: [UserCommand], overrides: [String: String], save: @escaping ([String: String]) -> Void, close: @escaping () -> Void) {
        let specs = CommandRegistry(user: commands).commands
        _map = State(initialValue: ShortcutMap(registry: specs, overrides: overrides))
        self.specs = specs; self.save = save; self.close = close
    }

    private func title(_ id: String) -> String { specs.first { $0.id == id }.map { $0.title ?? L($0.titleKey) } ?? id }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("settings.shortcuts")).font(.headline)
            List(specs) { s in
                HStack {
                    Text(s.title ?? L(s.titleKey))
                    Spacer()
                    if recording == s.id {
                        Text(L("sc.recording")).foregroundStyle(.secondary)
                        ChordRecorder(onChord: { record($0, for: s.id) }, onCancel: { recording = nil }).frame(width: 1, height: 1)
                    } else {
                        Button(map.chord(for: s.id)?.description ?? L("sc.none")) { recording = s.id; note = nil }
                            .buttonStyle(.bordered).font(.system(.body, design: .monospaced))
                        Button(L("sc.reset")) { map.reset(s.id); persist() }
                            .disabled(map.overrides[s.id] == nil)
                    }
                }
            }.frame(height: 340)
            if let p = pending {
                HStack {
                    Text(L("sc.conflict", title(p.other))).foregroundStyle(.orange)
                    Spacer()
                    Button(L("sc.replace")) { map.assign(p.chord, to: p.id, replacing: true); pending = nil; recording = nil; persist() }
                    Button(L("edit.cancel")) { pending = nil; recording = nil }
                }
            } else if let n = note { Text(n).foregroundStyle(.red).font(.caption) }
            Text(L("sc.fixedKeys")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("sc.resetAll")) { map.resetAll(); persist() }
                Spacer()
                Button(L("settings.done"), action: close).keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 520)
    }

    private func record(_ c: KeyChord, for id: String) {
        switch map.validate(c, for: id) {
        case .ok: map.assign(c, to: id); recording = nil; note = nil; persist()
        case .conflict(let other): pending = (id, c, other); note = nil
        case .reserved: note = L("sc.reserved", c.description); recording = nil
        case .needsModifier: note = L("sc.needsModifier"); recording = nil
        }
    }
    private func persist() { save(map.overrides) }
}

/// Settings → Commands (V14-AC-26): name + shell template with %f %F %s %d %o; shortcuts are set in Shortcuts.
struct UserCommandsView: View {
    @State var commands: [UserCommand]
    let save: ([UserCommand]) -> Void
    let close: () -> Void
    @State private var selected: UUID?

    private var index: Int? { commands.firstIndex { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("settings.commands")).font(.headline)
            List(commands, selection: $selected) { Text($0.name).tag($0.id) }.frame(height: 130)
            HStack {
                Button(L("uc.add")) {
                    let c = UserCommand(name: L("uc.newName"), template: "ls -la %s"); commands.append(c); selected = c.id; save(commands)
                }
                Button(L("uc.delete")) { if let i = index { commands.remove(at: i); selected = nil; save(commands) } }.disabled(index == nil)
            }
            if let i = index {
                TextField(L("uc.name"), text: Binding(get: { commands[i].name }, set: { commands[i].name = $0; save(commands) }))
                TextField(L("uc.template"), text: Binding(get: { commands[i].template }, set: { commands[i].template = $0; save(commands) }))
                    .font(.system(.body, design: .monospaced))
                Toggle(L("uc.terminal"), isOn: Binding(get: { commands[i].runInTerminal }, set: { commands[i].runInTerminal = $0; save(commands) }))
            }
            Text(L("uc.help")).font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button(L("settings.done"), action: close).keyboardShortcut(.defaultAction) }
        }.padding(16).frame(width: 520)
    }
}

/// Bounded output of a finished user command.
struct UserCommandOutputView: View {
    let title: String, result: UserCommandResult, close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text(L("uc.exit", Int(result.exitStatus))).foregroundStyle(result.exitStatus == 0 ? Color.secondary : Color.red)
            ScrollView { Text(result.output.isEmpty ? L("uc.noOutput") : result.output).font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: 260)
            HStack { Spacer(); Button(L("settings.done"), action: close).keyboardShortcut(.defaultAction) }
        }.padding(16).frame(width: 560)
    }
}
