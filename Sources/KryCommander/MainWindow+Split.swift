import AppKit
import SwiftUI
import KryCommanderCore

/// Split File… / Join Files… (V15 item 5). Every decision is Core (`FileSplit`, `FileJoin`); the work is a queue job (progress, Cancel, ⌘Z).
extension MainWindowController {
    @objc func splitFile() {
        guard active.zip == nil, active.remote == nil, let e = active.cursorTarget, e.kind == .file else { return }
        let source = e.url, dest = other.state.folder
        showSheet { close in
            SplitSheet(source: source, destination: dest, start: { [weak self] plan in
                close()
                DispatchQueue.main.async { self?.ops.run(split: plan, title: L("split.job", source.lastPathComponent)) }
            }, cancel: close)
        }
    }

    @objc func joinFiles() {
        guard active.zip == nil, active.remote == nil, let e = active.cursorTarget else { return }
        let dest = other.state.folder
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: dest.path)) ?? [])
        do {
            let plan = try FileJoin.plan(first: e.url, destination: dest, existing: existing)
            showSheet { close in
                JoinSheet(plan: plan, start: { [weak self] in
                    close()
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        let name = plan.originalName
                        let done: @Sendable (JoinVerdict?) -> Void = { [weak self] verdict in
                            Task { @MainActor [weak self] in self?.showJoinVerdict(verdict, name: name) }
                        }
                        self.ops.run(join: plan, title: L("join.job", name), report: done)
                    }
                }, cancel: close)
            }
        } catch { alert(message(for: error)) }
    }

    private func showJoinVerdict(_ v: JoinVerdict?, name: String) {
        switch v {
        case .verified: alert(L("join.verified", name))
        case .mismatch: alert(L("join.mismatch", name))
        case .notVerified: alert(L("join.notVerified", name))
        case .sumsUnusable: alert(L("join.sumsUnusable", name))
        case nil: break
        }
    }
}

struct SplitSheet: View {
    let source: URL, destination: URL
    let start: (SplitPlan) -> Void, cancel: () -> Void
    @State private var preset = SplitPreset.fat32
    @State private var custom = ""
    @State private var useCustom = false

    private var partSize: Int64? { useCustom ? SplitPreset.parse(custom) : preset.bytes }
    private var result: Result<SplitPlan, CoreError>? {
        guard let p = partSize, let size = try? FileMark.of(source).size else { return nil }
        do { return .success(try FileSplit.plan(source: source, size: size, partSize: p, destination: destination, mark: try FileMark.of(source))) }
        catch { return .failure(error) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("split.title", source.lastPathComponent)).font(.headline)
            Picker(L("split.size"), selection: $preset) {
                ForEach(SplitPreset.allCases, id: \.self) { Text(L($0.localizationKey)).tag($0) }
            }.disabled(useCustom)
            HStack {
                Toggle(L("split.custom"), isOn: $useCustom)
                TextField("500 MB", text: $custom).disabled(!useCustom).frame(width: 110)
            }
            Text(L("split.destination", destination.path)).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            switch result {
            case .success(let p):
                Text(L("split.summary", L(Plural.key("split.parts", p.parts.count, locale: uiLocale), p.parts.count), formatBytes(p.partSize), p.checksum.lastPathComponent))
                if !p.conflicts.isEmpty { Text(L("split.conflict", p.conflicts.joined(separator: ", "))).foregroundStyle(.red) }
            case .failure(let e): Text(message(for: e)).foregroundStyle(.red)
            case nil: Text(L("split.badSize")).foregroundStyle(.red)
            }
            HStack { Spacer(); Button(L("review.cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("review.confirm")) { if case .success(let p)? = result { start(p) } }.keyboardShortcut(.defaultAction)
                    .disabled({ if case .success(let p)? = result { return !p.conflicts.isEmpty }; return true }()) }
        }.padding(20).frame(width: 460)
    }
}

struct JoinSheet: View {
    let plan: JoinPlan
    let start: () -> Void, cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("join.title", plan.originalName)).font(.headline)
            Text(L("join.summary", L(Plural.key("split.parts", plan.parts.count, locale: uiLocale), plan.parts.count), formatBytes(plan.totalBytes), plan.output.lastPathComponent))
            Text(plan.sums == nil ? L("join.noSums") : L("join.sums", plan.sums!.lastPathComponent)).font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button(L("review.cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("review.confirm"), action: start).keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 460)
    }
}
