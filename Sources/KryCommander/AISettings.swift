import SwiftUI
import AppKit
import KryCommanderCore

/// Settings → AI (M4-AC-09). Off on first launch. The key goes to the Keychain only; the config JSON has no key field.
struct AISettingsSection: View {
    let ai: AIController
    @State private var cfg: AIConfig
    @State private var kind: Int                  // 0 = OpenAI-compatible, 1 = Anthropic
    @State private var base: String
    @State private var model: String
    @State private var key = ""
    @State private var hasKey = Keychain.read() != nil
    @State private var error: String?

    init(ai: AIController) {
        self.ai = ai
        let c = ai.config
        _cfg = State(initialValue: c)
        if case .anthropic = c.provider { _kind = State(initialValue: 1) } else { _kind = State(initialValue: 0) }
        _base = State(initialValue: c.provider.baseURL.absoluteString); _model = State(initialValue: c.provider.model)
    }

    /// Applies the editable fields; a bad URL keeps the previous provider and shows the reason.
    private func commit() {
        error = nil
        if let u = URL(string: base.trimmingCharacters(in: .whitespaces)) {
            do throws(AIError) {
                try AIConfig.checkBaseURL(u)
                cfg.provider = kind == 1 ? .anthropic(baseURL: u, model: model) : .openAICompatible(baseURL: u, model: model)
            } catch { self.error = L(error.localizationKey, error.subject) }
        } else { error = L("ai.error.invalidBaseURL", base) }
        ai.save(cfg)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings.ai")).font(.subheadline)
            Toggle(L("settings.ai.enable"), isOn: Binding(get: { cfg.enabled }, set: { cfg.enabled = $0; commit() }))
            Text(L("settings.ai.privacy")).font(.system(size: 11)).foregroundStyle(Color(nsColor: Theme.muted))
            Picker(L("settings.ai.provider"), selection: Binding(get: { kind }, set: { kind = $0; commit() })) {
                Text(L("settings.ai.openai")).tag(0)
                Text(L("settings.ai.anthropic")).tag(1)
            }
            TextField(L("settings.ai.baseURL"), text: $base).textFieldStyle(.roundedBorder).onSubmit(commit)
            TextField(L("settings.ai.model"), text: $model).textFieldStyle(.roundedBorder).onSubmit(commit)
            HStack {
                SecureField(hasKey ? L("settings.ai.keySaved") : L("settings.ai.key"), text: $key).textFieldStyle(.roundedBorder)
                Button(L("settings.ai.keySave")) {
                    let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !k.isEmpty, Keychain.save(k) { hasKey = true }
                    key = ""
                }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(L("settings.ai.keyDelete")) { Keychain.delete(); hasKey = false }.disabled(!hasKey)
            }
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.orange) }
            Text(L("settings.ai.roots")).font(.system(size: 11)).foregroundStyle(Color(nsColor: Theme.secondary))
            ForEach(cfg.approvedRoots, id: \.self) { u in
                HStack {
                    Text(u.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("settings.ai.rootRemove")) { cfg.approvedRoots.removeAll { $0 == u }; commit() }
                }
            }
            Button(L("settings.ai.rootAdd")) {
                let p = NSOpenPanel()
                p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
                p.prompt = L("settings.ai.rootAdd")
                if p.runModal() == .OK, let u = p.url, !cfg.approvedRoots.contains(u) {
                    cfg.approvedRoots.append(u.standardizedFileURL); commit()
                }
            }
        }
    }
}
