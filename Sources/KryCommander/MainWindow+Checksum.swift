import AppKit
import SwiftUI
import KryCommanderCore

/// Result of a checksum job, handed to the sheet on the main actor.
enum ChecksumResult: Sendable {
    case sums(algorithm: ChecksumAlgorithm, rows: [Checksum.Row], text: String)
    case verify(VerifyReport, name: String)
    case failed(CoreError)
}

/// Calculate Checksum / Verify Checksum File (V14 item 7). All decisions are Core (`Checksum`, `ChecksumFile`, `ChecksumVerify`);
/// the work runs as a queue job (progress, cancel, pause in Operations), the sheet shows the result.
extension MainWindowController {
    @objc func calculateChecksum() {
        guard active.zip == nil else { return alert(message(for: CoreError.unsupported("archive"))) }
        let targets = active.targetEntries.map(\.url), folder = active.state.folder
        guard !targets.isEmpty else { return }
        showSheet { close in
            ChecksumPicker(start: { [weak self] alg in
                close()
                DispatchQueue.main.async { self?.startChecksum(targets, algorithm: alg, folder: folder) }
            }, cancel: close)
        }
    }

    func startChecksum(_ targets: [URL], algorithm: ChecksumAlgorithm, folder: URL) {
        let title = L("checksum.job", targets.count == 1 ? targets[0].lastPathComponent : folder.lastPathComponent)
        ops.run(job: Job(title: title) { gate, progress in
            let started = Date()
            do {
                let files = try Checksum.collect(targets, base: folder, shouldStop: { Task.isCancelled })
                let rows = try Checksum.compute(files: files, algorithm: algorithm, provider: CryptoKitDigestProvider(),
                                                isPlaceholder: SearchSheet.isPlaceholder, shouldStop: { gate.waitIfPaused(); return Task.isCancelled },
                                                progress: { done, total in progress(OperationProgress(doneItems: 0, totalItems: files.count, doneBytes: done, totalBytes: total, started: started)) })
                let text = ChecksumFile.render(rows.compactMap { r in if case .digest(let h) = r.status { (r.path, h) } else { nil } }, algorithm: algorithm)
                await self.finish(.sums(algorithm: algorithm, rows: rows, text: text), targets: targets, folder: folder)
                return Outcome(planID: UUID(), status: .completed)
            } catch is CancellationError { return Outcome(planID: UUID(), status: .cancelled) }
            catch { let e = (error as? CoreError) ?? .io(path: folder.path, message: error.localizedDescription); return Outcome(planID: UUID(), status: .failed, error: e) }
        })
    }

    @objc func verifyChecksum() {
        guard active.zip == nil, let url = active.cursorTarget?.url else { return }
        verifyChecksum(file: url)
    }

    func verifyChecksum(file: URL) {
        ops.run(job: Job(title: L("checksum.verifyJob", file.lastPathComponent)) { gate, progress in
            let started = Date()
            do {
                let report = try ChecksumVerify.run(file, provider: CryptoKitDigestProvider(), isPlaceholder: SearchSheet.isPlaceholder,
                                                    shouldStop: { gate.waitIfPaused(); return Task.isCancelled },
                                                    progress: { done, total in progress(OperationProgress(totalItems: 0, doneBytes: done, totalBytes: total, started: started)) })
                await self.finish(.verify(report, name: file.lastPathComponent), targets: [], folder: file.deletingLastPathComponent())
                return Outcome(planID: UUID(), status: .completed)
            } catch is CancellationError { return Outcome(planID: UUID(), status: .cancelled) }
            catch { let e = (error as? CoreError) ?? .io(path: file.path, message: error.localizedDescription); return Outcome(planID: UUID(), status: .failed, error: e) }
        })
    }

    @MainActor private func finish(_ r: ChecksumResult, targets: [URL], folder: URL) {
        showSheet { close in
            ChecksumResultSheet(result: r, copy: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString($0, forType: .string) },
                                save: { [weak self] text, alg in
                close()
                DispatchQueue.main.async { self?.saveChecksumFile(text, algorithm: alg, targets: targets, folder: folder) }
            }, close: close)
        }
    }

    /// Staged text + a normal copy plan: review sheet, queue, journal, ⌘Z. A taken name is a conflict, never an overwrite.
    func saveChecksumFile(_ text: String, algorithm: ChecksumAlgorithm, targets: [URL], folder: URL) {
        let name = ChecksumFile.fileName(for: targets, in: folder, algorithm: algorithm)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("krycommander-sums-\(UUID().uuidString)")
        do throws(CoreError) { present(try planner.publish(checksumText: text, name: name, into: folder, staging: staging)) }
        catch { alert(message(for: error)) }
    }
}

struct ChecksumPicker: View {
    @State var algorithm = ChecksumAlgorithm.sha256
    let start: (ChecksumAlgorithm) -> Void, cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("checksum.title")).font(.headline)
            Picker(L("checksum.algorithm"), selection: $algorithm) {
                Text("SHA-256").tag(ChecksumAlgorithm.sha256); Text("SHA-1").tag(ChecksumAlgorithm.sha1); Text("MD5").tag(ChecksumAlgorithm.md5)
            }.pickerStyle(.segmented)
            HStack { Spacer(); Button(L("review.cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("review.confirm")) { start(algorithm) }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 360)
    }
}

struct ChecksumResultSheet: View {
    let result: ChecksumResult
    let copy: (String) -> Void
    let save: (String, ChecksumAlgorithm) -> Void
    let close: () -> Void

    private func label(_ s: VerifyStatus) -> String { L("checksum.status." + s.rawValue) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch result {
            case .sums(let alg, let rows, let text):
                Text(L("checksum.title") + " · " + alg.bsdTag).font(.headline)
                List(Array(rows.enumerated()), id: \.offset) { _, r in
                    HStack {
                        Text(r.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        switch r.status {
                        case .digest(let h): Text(h).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        case .notDownloaded: Text(L("checksum.notDownloaded")).foregroundStyle(.secondary)
                        case .failed: Text(L("checksum.failed")).foregroundStyle(.red)
                        }
                    }
                }.frame(height: 260)
                HStack { Spacer()
                    Button(L("checksum.copy")) { copy(text) }.disabled(text.isEmpty)
                    Button(L("checksum.save")) { save(text, alg) }.disabled(text.isEmpty)
                    Button(L("checksum.close"), action: close).keyboardShortcut(.defaultAction) }
            case .verify(let report, let name):
                Text(L("checksum.verifyTitle", name)).font(.headline)
                Text(report.summary(locale: uiLocale).map { L($0.key, $0.count) }.joined(separator: " · ")).foregroundStyle(.secondary)
                List {
                    ForEach(report.rows, id: \.line) { r in
                        HStack { Text(r.path).lineLimit(1).truncationMode(.middle); Spacer()
                            Text(label(r.status)).foregroundStyle(r.status == .pass ? Color.green : r.status == .fail || r.status == .unsafePath ? Color.red : Color.orange) }
                    }
                    ForEach(report.malformed, id: \.self) { Text(L("checksum.malformed", $0)).foregroundStyle(.orange) }
                }.frame(height: 260)
                HStack { Spacer(); Button(L("checksum.close"), action: close).keyboardShortcut(.defaultAction) }
            case .failed(let e):
                Text(message(for: e)); HStack { Spacer(); Button(L("checksum.close"), action: close) }
            }
        }.padding(20).frame(width: 640)
    }
}
