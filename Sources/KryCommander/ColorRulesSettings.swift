import AppKit
import SwiftUI
import KryCommanderCore

extension MainWindowController {
    /// Settings → Colours (`/colors`): the sheet edits an ordered list; Core validates and drops bad rules on save.
    @objc func showColorRules() {
        showSheet { close in
            ColorRulesView(rules: workspace.colorRules.rules, save: { [weak self] rules in
                guard let self else { return }
                self.workspace.colorRules = ColorRules(rules)
                self.persist()
                for p in [self.left, self.right] { p.canvas?.stamp = nil; p.table.reloadData(); p.refreshView() }
            }, close: close)
        }
    }
}

extension Theme {
    /// A rule's `#RRGGBB` as a colour; nil for anything Core would have refused.
    static func ruleColor(_ rule: ColorRule?) -> NSColor? {
        guard let c = rule?.rgb else { return nil }
        return NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }
}

struct ColorRulesView: View {
    @State private var rules: [ColorRule]
    @State private var selection: Int?
    let save: ([ColorRule]) -> Void, close: () -> Void
    init(rules: [ColorRule], save: @escaping ([ColorRule]) -> Void, close: @escaping () -> Void) { _rules = State(initialValue: rules); self.save = save; self.close = close }

    private func color(_ i: Int) -> Binding<Color> {
        Binding(get: { let c = rules[i].rgb ?? (0, 0, 0); return Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255) },
                set: { n in
                    let ns = NSColor(n).usingColorSpace(.sRGB) ?? .black
                    rules[i].hex = String(format: "#%02X%02X%02X", Int((ns.redComponent * 255).rounded()), Int((ns.greenComponent * 255).rounded()), Int((ns.blueComponent * 255).rounded()))
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("colors.title")).font(.headline)
            Text(L("colors.hint")).font(.caption).foregroundStyle(.secondary)
            List(selection: $selection) {
                ForEach(rules.indices, id: \.self) { i in
                    HStack {
                        TextField(L("colors.pattern"), text: $rules[i].patterns).frame(minWidth: 160)
                        Picker("", selection: $rules[i].target) {
                            Text(L("colors.files")).tag(ColorRule.Target.files); Text(L("colors.folders")).tag(ColorRule.Target.folders); Text(L("colors.both")).tag(ColorRule.Target.both)
                        }.labelsHidden().frame(width: 110)
                        ColorPicker("", selection: color(i), supportsOpacity: false).labelsHidden()
                    }.tag(i)
                }
            }.frame(height: 220)
            HStack {
                Button(L("colors.add")) { if rules.count < ColorRules.limit { rules.append(ColorRule(patterns: "*.pdf", target: .files, hex: "#E5484D")); selection = rules.count - 1 } }
                    .disabled(rules.count >= ColorRules.limit)
                Button(L("colors.remove")) { if let s = selection, rules.indices.contains(s) { rules.remove(at: s); selection = nil } }.disabled(selection == nil)
                Button(L("colors.up")) { if let s = selection, s > 0 { rules.swapAt(s, s - 1); selection = s - 1 } }.disabled((selection ?? 0) == 0)
                Button(L("colors.down")) { if let s = selection, s < rules.count - 1 { rules.swapAt(s, s + 1); selection = s + 1 } }.disabled(selection == nil || selection! >= rules.count - 1)
                Spacer()
                Button(L("review.cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(L("review.confirm")) { save(rules); close() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 520)
    }
}
