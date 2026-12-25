import AppKit
import SwiftUI
import KryCommanderCore

// MARK: M4 AI glue (decisions are in Core: AIAgentLoop, ProposalValidator, ProposalReview, BatchRunner)

extension MainWindowController {
    private func aiMessage(_ e: AIError) -> String {
        usage.log(.error(key: e.localizationKey))
        return L(e.localizationKey, e.subject)
    }

    /// Palette "Ask AI" / `/ask text`. With AI off nothing is built, nothing is sent.
    func askAI(_ raw: String) {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { status.stringValue = L("ai.askHint"); return }
        guard ai.config.enabled else { alert(L("ai.off")); return }
        guard !ai.isRunning else { status.stringValue = L("ai.busy"); return }
        do throws(AIError) { try ai.config.requireReady() } catch { alert(aiMessage(error)); return }
        guard let key = Keychain.read(), !key.isEmpty else { alert(aiMessage(.noKey)); return }
        usage.log(.aiPrompt(prompt))
        let loop = AIAgentLoop(isPlaceholder: Cloud.isPlaceholder, config: ai.config, apiKey: key, transport: URLSessionTransport(), pdfText: AIController.pdfText)
        status.stringValue = L("ai.working")
        ai.task = Task { [weak self] in
            let r = await loop.run(prompt: prompt)
            self?.aiFinished(r, loop)
        }
    }

    private func aiFinished(_ r: AIRunResult, _ loop: AIAgentLoop) {
        ai.task = nil
        switch r {
        case .answer(let text, let files): status.stringValue = L("status.done"); showAnswer(text, files)
        case .proposal(let raw, _): handleProposal(raw, loop)
        case .capped(let reason): askContinue(reason, loop)
        case .failed(let e): status.stringValue = L("status.failed"); alert(aiMessage(e))
        case .cancelled: status.stringValue = L("status.cancelled")
        }
    }

    /// Non-modal panel: the panes stay usable while the answer is open (M4-AC-10).
    private func showAnswer(_ text: String, _ files: [AIFileRef]) {
        ai.answerPanel?.close()
        let view = AnswerView(text: text, files: files, reveal: { [weak self] url in
            self?.active.go(to: url.deletingLastPathComponent(), focus: url.lastPathComponent); self?.active.focus()
        })
        let p = NSPanel(contentViewController: NSHostingController(rootView: view.appTint()))
        p.title = L("ai.answer.title"); p.styleMask = [.titled, .closable, .resizable, .utilityWindow]
        p.isFloatingPanel = true; p.setContentSize(NSSize(width: 560, height: 400))
        ai.answerPanel = p
        p.makeKeyAndOrderFront(nil)
    }

    private func askContinue(_ reason: AICapReason, _ loop: AIAgentLoop) {
        status.stringValue = L("ai.paused")
        let a = NSAlert()
        a.messageText = L("ai.capped", L("ai.cap.\(reason.rawValue)"))
        a.addButton(withTitle: L("ai.continue")); a.addButton(withTitle: L("ai.stop"))
        a.beginSheetModal(for: window!) { [weak self] resp in
            Task { @MainActor in
                guard let self, resp == .alertFirstButtonReturn else { self?.status.stringValue = L("status.cancelled"); return }
                self.status.stringValue = L("ai.working")
                self.ai.task = Task { [weak self] in
                    let r = await loop.continue()
                    self?.aiFinished(r, loop)
                }
            }
        }
    }

    // MARK: proposals

    private func handleProposal(_ raw: Data, _ loop: AIAgentLoop) {
        switch ProposalValidator(roots: loop.toolbox.roots).validate(raw, files: loop.toolbox.files) {
        case .failure(let p):
            status.stringValue = L("status.failed")
            var lines = p.list.map { x in
                (x.index.map { "#\($0 + 1) " } ?? "") + L(x.localizationKey, x.detail)
            }
            if p.more { lines.append("…") }
            let a = NSAlert(); a.messageText = L("ai.problems.title"); a.informativeText = lines.joined(separator: "\n")
            a.beginSheetModal(for: window!)
        case .success(let prop):
            ai.pending = ProposalReview(prop); ai.pendingRoots = loop.toolbox.roots.roots
            status.stringValue = L("ai.proposalReady", prop.steps.count)
            showProposal()
        }
    }

    @objc func showProposal() {
        guard let review = ai.pending else { status.stringValue = L("ai.proposal.none"); return }
        showSheet { close in
            ProposalReviewSheet(initial: review, update: { [weak self] in self?.ai.pending = $0 },
                                run: { [weak self] steps in close(); DispatchQueue.main.async { self?.runBatch(steps) } },
                                close: close)
        }
    }

    private func runBatch(_ steps: [ProposalStep]) {
        guard !steps.isEmpty else { return }
        guard ai.gate.begin() else { status.stringValue = L("ai.busy"); return }   // cleared in batchFinished
        // One queue job (ADR 0007): it waits behind a running copy, and a copy the user starts meanwhile waits behind it.
        let runner = BatchRunner(roots: ai.pendingRoots, trash: WorkspaceTrash(), journal: journal)
        status.stringValue = L("status.working")
        ops.run(proposal: steps, runner: runner) { [weak self] r in DispatchQueue.main.async { self?.batchFinished(r) } }
    }

    private func batchFinished(_ r: BatchReport) {
        ai.gate.finish()
        if let e = r.precheck {                          // nothing was touched: the proposal stays open for another try
            status.stringValue = L("status.failed"); alert(L("ai.batch.precheck", message(for: e))); return
        }
        let done = r.steps.filter { $0.status == .done }.count
        if done > 0 { ai.pending = nil }                 // marks changed: the old proposal is stale
        if r.completed { status.stringValue = L("ai.batch.done", done) }
        else {
            status.stringValue = L("status.failed")
            var why = ""
            for s in r.steps { if case .failed(let e) = s.status { why = message(for: e); break } }
            alert(L("ai.batch.partial", done, r.steps.count - done, why))
        }
        left.reload(); right.reload()
    }

    // MARK: batch undo (Operations list)

    func reviewUndoBatch(_ id: UUID, _ all: [OperationRecord]) {
        do {
            let plans = try UndoPlanner().plan(undoBatch: id, all: all)
            showSheet { close in
                UndoBatchSheet(plans: plans, confirm: { [weak self] in close(); self?.ops.run(undoBatch: plans) }, cancel: close)
            }
        } catch { alert(message(for: error)) }
    }
}
