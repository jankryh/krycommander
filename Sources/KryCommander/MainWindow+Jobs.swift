import AppKit
import SwiftUI
import KryCommanderCore

/// Operations popover wiring: status-bar button with an active-job badge, ⌥⌘J, `/jobs`.
extension MainWindowController {
    func setupJobsButton() {
        jobsButton.isBordered = false; jobsButton.font = .systemFont(ofSize: 11)
        jobsButton.target = self; jobsButton.action = #selector(showJobs)
        jobsButton.translatesAutoresizingMaskIntoConstraints = false
        jobsButton.isHidden = true
    }

    func jobsChanged(_ jobs: [JobSnapshot]) {
        let activeCount = jobs.filter { [.queued, .running, .paused].contains($0.state) }.count
        let failures = jobs.contains { $0.hasFailures }
        jobsButton.isHidden = jobs.isEmpty
        jobsButton.title = (activeCount > 0 ? L("jobs.badge", activeCount) : L("jobs.button")) + (failures ? " ⚠︎" : "")
        if let p = jobsPopover, p.isShown { p.contentViewController = NSHostingController(rootView: OperationsPopover(jobs: jobs, ops: ops)) }
    }

    @objc func showJobs() {
        if let p = jobsPopover, p.isShown { p.close(); return }
        let p = NSPopover(); p.behavior = .transient
        p.contentViewController = NSHostingController(rootView: OperationsPopover(jobs: ops.jobs, ops: ops))
        p.show(relativeTo: jobsButton.bounds, of: jobsButton, preferredEdge: .maxY)
        jobsPopover = p
    }
}
