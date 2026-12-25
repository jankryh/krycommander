import AppKit
import PDFKit
import KryCommanderCore

/// App-side state of the AI feature: the persisted config (never the key), the running task and the open proposal.
/// Every decision (limits, validation, planning) is Core; this only holds state for the windows.
@MainActor final class AIController {
    static let configKey = "ai.config"
    private(set) var config: AIConfig
    var task: Task<Void, Never>?
    var pending: ProposalReview?
    var pendingRoots: [URL] = []
    var gate = ProposalGate()
    var answerPanel: NSPanel?
    var isRunning: Bool { task != nil }

    init() {
        let d = UserDefaults.standard.data(forKey: Self.configKey)
        config = d.flatMap { try? JSONDecoder().decode(AIConfig.self, from: $0) } ?? AIConfig()   // default: off
    }

    func save(_ c: AIConfig) {
        config = c
        UserDefaults.standard.set(try? JSONEncoder().encode(c), forKey: Self.configKey)
    }

    func cancel() { task?.cancel() }

    /// PDF text for `read_file` (Core cannot import PDFKit).
    static let pdfText: @Sendable (URL) -> String? = { PDFDocument(url: $0)?.string }
}
