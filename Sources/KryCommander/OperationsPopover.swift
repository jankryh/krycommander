import SwiftUI
import KryCommanderCore

/// Operations popover (⌥⌘J, `/jobs`): every job of the session with progress, Pause/Resume, Cancel and failure Retry/Skip.
struct OperationsPopover: View {
    let jobs: [JobSnapshot]
    let ops: OperationsController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("jobs.title")).font(.headline)
                Spacer()
                Button(L("jobs.clear")) { ops.clearFinished() }.disabled(!jobs.contains { finished($0) })
            }
            if jobs.isEmpty { Text(L("jobs.empty")).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(jobs) { JobRow(job: $0, ops: ops) }
                }
            }
        }
        .padding(12).frame(width: 420, height: min(420, 90 + CGFloat(jobs.count) * 70))
        .background(Color(nsColor: .windowBackgroundColor))   // opaque: the translucent popover let the list bleed through
    }
    private func finished(_ j: JobSnapshot) -> Bool { ![.queued, .running, .paused].contains(j.state) }
}

private struct JobRow: View {
    let job: JobSnapshot
    let ops: OperationsController
    @State private var showFailures = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(job.title).lineLimit(1)
                Spacer()
                if job.state == .running || job.state == .paused || job.state == .queued {
                    Button(job.state == .paused ? L("jobs.resume") : L("jobs.pause")) {
                        job.state == .paused ? ops.resume(job.id) : ops.pause(job.id)
                    }
                    Button(L("jobs.cancel")) { ops.cancel(job.id) }
                } else {
                    Text(L("jobs.state.\(job.state.rawValue)")).foregroundStyle(.secondary)
                }
            }
            if let p = job.progress, job.state == .running || job.state == .paused {
                ProgressView(value: Double(p.doneBytes > 0 ? p.doneBytes : Int64(p.doneItems)),
                             total: Double(max(p.doneBytes > 0 ? p.totalBytes : Int64(p.totalItems), 1)))
                Text(detail(p)).font(.caption).foregroundStyle(.secondary)
            } else if job.state == .queued {
                Text(L("jobs.state.queued")).font(.caption).foregroundStyle(.secondary)
            }
            if job.hasFailures {
                DisclosureGroup(L("jobs.failures", job.failures.count), isExpanded: $showFailures) {
                    ForEach(Array(job.failures.enumerated()), id: \.offset) { _, f in
                        Text("\(f.node.source.lastPathComponent): \(L(f.error.localizationKey, f.error.subject ?? ""))")
                            .font(.caption).lineLimit(2)
                    }
                    HStack {
                        Button(L("jobs.retry")) { ops.retry(job.id) }
                        Button(L("jobs.skip")) { ops.skip(job.id) }
                    }
                }
            }
        }
    }

    private func detail(_ p: OperationProgress) -> String {
        let now = Date()
        let rate = p.bytesPerSecond(now: now).map { formatBytes(Int64($0)) + "/s" } ?? "…"
        let eta = p.eta(now: now).map { Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow)) } ?? "…"
        return L("jobs.detail", p.doneItems, p.totalItems, formatBytes(p.doneBytes), formatBytes(p.totalBytes), rate, eta)
    }
}
