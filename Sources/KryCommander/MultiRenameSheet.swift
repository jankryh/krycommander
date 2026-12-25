import SwiftUI
import KryCommanderCore

/// Multi-Rename (V13-AC-38). Every decision is Core (`MultiRename.preview`, `canStart`, `Planner.batchRename`);
/// this view edits the spec and lists the rows. Start hands the pairs back; the window plans, reviews and queues them.
struct MultiRenameSheet: View {
    @State var spec: MultiRenameSpec
    let items: [RenameItem]
    let existing: Set<String>
    var existingIn: [String: Set<String>] = [:]   // branch view: names per folder
    let start: (MultiRenameSpec, [(URL, String)]) -> Void
    let cancel: () -> Void

    private var result: (rows: [RenameRow], error: CoreError?) {
        do throws(CoreError) { return (try MultiRename.preview(items: items, spec: spec, existing: existing, existingIn: existingIn), nil) }
        catch { return ([], error) }
    }

    var body: some View {
        let r = result
        VStack(alignment: .leading, spacing: 10) {
            Text(L("multirename.title", items.count)).font(.headline)
            HStack {
                field(L("multirename.nameMask"), $spec.nameMask)
                field(L("multirename.extMask"), $spec.extMask)
            }
            HStack(spacing: 6) {
                ForEach(["[N]", "[N2-5]", "[E]", "[C]", "[P]", "[Y]", "[M]", "[D]", "[h]", "[m]", "[s]"], id: \.self) { p in
                    Button(p) { spec.nameMask += p }.buttonStyle(.bordered).controlSize(.small)   // appends: SwiftUI exposes no caret
                }
            }
            HStack {
                field(L("multirename.search"), $spec.search)
                field(L("multirename.replace"), $spec.replace)
            }
            HStack {
                Toggle(L("multirename.regex"), isOn: $spec.regex)
                Toggle(L("multirename.caseSensitive"), isOn: $spec.caseSensitive)
                Toggle(L("multirename.replaceAll"), isOn: $spec.replaceAll)
            }
            HStack {
                Text(L("multirename.case")).font(.caption).foregroundStyle(.secondary)   // same label style and left edge as the counter fields
                Picker("", selection: $spec.caseMode) {
                    Text(L("multirename.case.unchanged")).tag(RenameCase.unchanged)
                    Text(L("multirename.case.lower")).tag(RenameCase.lower)
                    Text(L("multirename.case.upper")).tag(RenameCase.upper)
                    Text(L("multirename.case.firstUpper")).tag(RenameCase.firstUpper)
                }.labelsHidden().frame(width: 200)
                Spacer()
            }
            HStack(spacing: 16) {
                number(L("multirename.counterStart"), \.counterStart)
                number(L("multirename.counterStep"), \.counterStep)
                number(L("multirename.counterDigits"), \.counterDigits)
                Spacer()
            }
            if let e = r.error { Text(message(for: e)).foregroundStyle(.red) }
            HStack {
                Text(L("multirename.col.original")).frame(maxWidth: .infinity, alignment: .leading)
                Text("").frame(width: 14)
                Text(L("multirename.col.new")).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 8)
            List(Array(r.rows.enumerated()), id: \.offset) { _, row in
                HStack {
                    Text(row.item.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text("→")
                    Text(row.newName).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(row.status == .ok || row.status == .unchanged ? Color.primary : Color.red)
                    if let why = row.reason { Text(message(for: why)).font(.caption).foregroundStyle(.red).lineLimit(1) }
                }.font(.system(size: 12))
            }.frame(minHeight: 200)
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("multirename.start")) { start(spec, MultiRename.pairs(r.rows)) }
                    .keyboardShortcut(.defaultAction).disabled(r.error != nil || !MultiRename.canStart(r.rows))
            }
        }
        .padding(16).frame(width: 720, height: 560)
    }

    /// Editable integer with a stepper; every edit goes through Core (`MultiRename.sanitized`: digits 1...20, step ≠ 0).
    private func number(_ title: String, _ kp: WritableKeyPath<MultiRenameSpec, Int>) -> some View {
        let v = Binding(get: { spec[keyPath: kp] }, set: { spec[keyPath: kp] = $0; spec = MultiRename.sanitized(spec) })
        return HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("", value: v, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 60).multilineTextAlignment(.trailing)
            Stepper("", value: v).labelsHidden()
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("", text: text).textFieldStyle(.roundedBorder)
        }
    }
}
