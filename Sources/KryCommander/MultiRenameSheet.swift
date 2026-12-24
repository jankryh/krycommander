import SwiftUI
import KryCommanderCore

/// Multi-Rename (V13-AC-38). Every decision is Core (`MultiRename.preview`, `canStart`, `Planner.batchRename`);
/// this view edits the spec and lists the rows. Start hands the pairs back; the window plans, reviews and queues them.
struct MultiRenameSheet: View {
    @State var spec: MultiRenameSpec
    let items: [RenameItem]
    let existing: Set<String>
    let start: (MultiRenameSpec, [(URL, String)]) -> Void
    let cancel: () -> Void

    private var result: (rows: [RenameRow], error: CoreError?) {
        do throws(CoreError) { return (try MultiRename.preview(items: items, spec: spec, existing: existing), nil) }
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
                Picker(L("multirename.case"), selection: $spec.caseMode) {
                    Text(L("multirename.case.unchanged")).tag(RenameCase.unchanged)
                    Text(L("multirename.case.lower")).tag(RenameCase.lower)
                    Text(L("multirename.case.upper")).tag(RenameCase.upper)
                    Text(L("multirename.case.firstUpper")).tag(RenameCase.firstUpper)
                }.frame(width: 220)
            }
            HStack {
                Stepper(L("multirename.counterStart", spec.counterStart), value: $spec.counterStart)
                Stepper(L("multirename.counterStep", spec.counterStep), value: $spec.counterStep)
                Stepper(L("multirename.counterDigits", spec.counterDigits), value: $spec.counterDigits, in: 1...10)
            }
            if let e = r.error { Text(message(for: e)).foregroundStyle(.red) }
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

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("", text: text).textFieldStyle(.roundedBorder)
        }
    }
}
