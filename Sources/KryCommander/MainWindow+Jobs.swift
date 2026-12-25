import AppKit
import SwiftUI
import KryCommanderCore

/// Operations popover wiring: status-bar button with an active-job badge, ⌥⌘J, `/jobs`.
extension MainWindowController {
    func setupJobsButton() {
        jobsButton.isBordered = false; jobsButton.font = .systemFont(ofSize: 11)
        jobsButton.target = self; jobsButton.action = #selector(showJobs)
        jobsButton.translatesAutoresizingMaskIntoConstraints = false
        jobsButton.title = L("jobs.button")   // always visible: an empty list says so in the popover
    }

    func jobsChanged(_ jobs: [JobSnapshot]) {
        let activeCount = jobs.filter { [.queued, .running, .paused].contains($0.state) }.count
        let failures = jobs.contains { $0.hasFailures }
        jobsButton.title = (activeCount > 0 ? L("jobs.badge", activeCount) : L("jobs.button")) + (failures ? " ⚠︎" : "")
        if let p = jobsPopover, p.isShown { p.contentViewController = NSHostingController(rootView: OperationsPopover(jobs: jobs, ops: ops).appTint()) }
    }

    @objc func showJobs() {
        if let p = jobsPopover, p.isShown { p.close(); return }
        let p = NSPopover(); p.behavior = .transient
        p.appearance = jobsButton.window?.effectiveAppearance   // follow the app's Light/Dark setting, not the system's
        p.contentViewController = NSHostingController(rootView: OperationsPopover(jobs: ops.jobs, ops: ops).appTint())
        // The button sits at the window's right edge, so a popover centred on it ran past the screen in full screen.
        // NSPopover refuses to show for a positioning rect outside its view, so anchor to the status bar (it spans the
        // window) at a point clamped so the whole panel fits: centre ≤ bar width − half the panel − margin.
        let half: CGFloat = 223, margin: CGFloat = 60   // half of the popover window incl. its shadow; margin also covers the arrow inset
        let host = jobsButton.superview ?? jobsButton
        let btn = jobsButton.convert(jobsButton.bounds, to: host)
        let x = min(btn.midX, host.bounds.maxX - half - margin)
        let anchor = NSRect(x: max(x, host.bounds.minX + 1), y: btn.minY, width: 1, height: btn.height)
        p.show(relativeTo: anchor, of: host, preferredEdge: .maxY)
        jobsPopover = p
    }
}
