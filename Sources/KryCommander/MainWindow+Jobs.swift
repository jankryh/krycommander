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
        p.appearance = jobsButton.window?.effectiveAppearance   // follow the app's Light/Dark setting, not the system's
        p.contentViewController = NSHostingController(rootView: OperationsPopover(jobs: ops.jobs, ops: ops))
        // The button sits at the window's (and in full screen the screen's) right edge. A popover centred on any
        // point of it ran past the screen, so anchor it far enough left that the whole 420 pt panel fits inside
        // the window's visible screen area, with the arrow still pointing up from the status bar.
        let width: CGFloat = 440, margin: CGFloat = 8
        var x: CGFloat = 0
        if let win = jobsButton.window, let screen = win.screen ?? NSScreen.main {
            let btnOnScreen = win.convertToScreen(jobsButton.convert(jobsButton.bounds, to: nil))
            let rightLimit = min(screen.visibleFrame.maxX, win.frame.maxX) - margin
            let overflow = (btnOnScreen.minX + width / 2) - rightLimit
            if overflow > 0 { x = -overflow }
        }
        let anchor = NSRect(x: x, y: 0, width: 1, height: jobsButton.bounds.height)
        p.show(relativeTo: anchor, of: jobsButton, preferredEdge: .maxY)
        jobsPopover = p
    }
}
