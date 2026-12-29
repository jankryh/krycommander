import SwiftUI
import KryCommanderCore

/// Settings → Appearance (M2-AC-19), zoom (M2-AC-25, same value as Cmd+= / Cmd+-) and the inline-rename option (M2-AC-26).
/// Changes apply immediately through `change`; the window controller persists them.
struct SettingsView: View {
    @State var s: WorkspaceState
    let change: (WorkspaceState) -> Void
    let close: () -> Void
    let usage: Usage
    let ai: AIController
    let exportReport: () -> Void
    let openShortcuts: () -> Void
    let openCommands: () -> Void
    let openColors: () -> Void
    let openToolbar: () -> Void
    @State private var logOn: Bool
    @State private var promptsOn: Bool
    @State private var confirmDelete = false
    @State private var language = AppLanguage.current

    init(initial: WorkspaceState, usage: Usage, ai: AIController, exportReport: @escaping () -> Void,
         openShortcuts: @escaping () -> Void, openCommands: @escaping () -> Void, openColors: @escaping () -> Void, openToolbar: @escaping () -> Void,
         change: @escaping (WorkspaceState) -> Void, close: @escaping () -> Void) {
        _s = State(initialValue: initial); self.change = change; self.close = close
        self.usage = usage; self.exportReport = exportReport; self.ai = ai
        self.openShortcuts = openShortcuts; self.openCommands = openCommands; self.openColors = openColors; self.openToolbar = openToolbar
        _logOn = State(initialValue: usage.isEnabled); _promptsOn = State(initialValue: usage.recordsPrompts)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("settings.title")).font(.headline)
            Picker(L("settings.mode"), selection: Binding(get: { s.mode }, set: { s.mode = $0; change(s) })) {
                Text(L("settings.mode.system")).tag(AppearanceMode.system)
                Text(L("settings.mode.light")).tag(AppearanceMode.light)
                Text(L("settings.mode.dark")).tag(AppearanceMode.dark)
            }.pickerStyle(.segmented)
            Picker(L("settings.accent"), selection: Binding(get: { s.accent }, set: { s.accent = $0; change(s) })) {
                Text(L("settings.accent.system")).tag(AccentChoice.system)
                Text(L("settings.accent.blue")).tag(AccentChoice.blue)
                Text(L("settings.accent.green")).tag(AccentChoice.green)
                Text(L("settings.accent.orange")).tag(AccentChoice.orange)
                Text(L("settings.accent.purple")).tag(AccentChoice.purple)
            }
            HStack {
                Text(L("settings.zoom", s.zoom.percent))
                Spacer()
                Button("−") { s.zoom = s.zoom.zoomedOut(); change(s) }
                Button("100 %") { s.zoom = .reset; change(s) }
                Button("+") { s.zoom = s.zoom.zoomedIn(); change(s) }
            }
            Toggle(L("settings.renameInline"), isOn: Binding(get: { s.renameInline }, set: { s.renameInline = $0; change(s) }))
            Toggle(L("settings.updates.auto"), isOn: Binding(get: { s.updates.autoCheck }, set: { s.updates.autoCheck = $0; change(s) }))
            Toggle(L("settings.discovery"), isOn: Binding(get: { s.network.discovery }, set: { s.network.discovery = $0; change(s) }))
            Picker(L("settings.language"), selection: Binding(get: { language }, set: { language = $0; AppLanguage.set($0) })) {
                Text(L("settings.language.system")).tag("")
                Text("English").tag("en")
                Text("Čeština").tag("cs")
            }
            if language != AppLanguage.atLaunch {
                HStack {
                    Text(L("settings.language.restart")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("settings.language.relaunch"), action: AppLanguage.relaunch)
                }
            }
            HStack {
                Button(L("settings.shortcuts") + "…", action: openShortcuts)
                Button(L("settings.commands") + "…", action: openCommands)
                Button(L("settings.colors") + "…", action: openColors)
                Button(L("settings.toolbar"), action: openToolbar)
            }
            Divider()
            Text(L("settings.usage")).font(.subheadline)
            Toggle(L("settings.usage.on"), isOn: Binding(get: { logOn }, set: { logOn = $0; usage.set(enabled: logOn, prompts: promptsOn) }))
            Toggle(L("settings.usage.prompts"), isOn: Binding(get: { promptsOn }, set: { promptsOn = $0; usage.set(enabled: logOn, prompts: promptsOn) }))
            HStack {
                Button(L("settings.usage.export"), action: exportReport)
                Button(L("settings.usage.delete")) { confirmDelete = true }
            }
            .confirmationDialog(L("settings.usage.deleteConfirm"), isPresented: $confirmDelete) {
                Button(L("settings.usage.delete"), role: .destructive) { usage.deleteAll() }
                Button(L("edit.cancel"), role: .cancel) {}
            }
            Divider()
            AISettingsSection(ai: ai)
            HStack { Spacer(); Button(L("settings.done"), action: close).keyboardShortcut(.defaultAction) }
        }.padding(16).frame(width: 500)
        .tint(Color(nsColor: Theme.accentColor(s.accent)))   // follows the picker live; the sheet's appTint was read once at open
    }
}
