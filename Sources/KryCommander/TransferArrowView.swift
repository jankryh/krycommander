import AppKit
import KryCommanderCore

/// The copy/move direction arrow (1.7): an overlay above the split view that only draws. It never takes clicks or drops;
/// `TransferArrow` (Core) decides whether, which way and what it says.
@MainActor final class TransferArrowView: NSView {
    /// Set by `transfer()` for the review sheet of ⇧⌘C / ⇧⌘M; `present` takes it once, so a later trash or paste shows none.
    var pending: TransferArrow?
    var dividerX: () -> CGFloat = { 0 }
    private var arrow: TransferArrow?
    private var seq = -1, count = 0, sameVolume = false      // per drag: the URL count and the volume check run once

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; alphaValue = 0; isHidden = true }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { return nil }       // clicks and drops go to the panes underneath

    func takePending() -> TransferArrow? { defer { pending = nil }; return pending }

    func show(_ a: TransferArrow?) {
        guard let a else { hide(); return }
        arrow = a; needsDisplay = true
        guard isHidden || alphaValue < 1 else { return }
        isHidden = false
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
    }

    func hide() {
        arrow = nil
        guard !isHidden else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { alphaValue = 0; isHidden = true; return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in MainActor.assumeIsolated { if self?.arrow == nil { self?.isHidden = true } } })
    }

    // MARK: drag glue (called by the target pane while a drag is over it)

    /// `source == nil` = not a pane (Finder). The URL count and the volume are read once per drag, the volume off main.
    func dragOver(source: PaneSide?, target: PaneSide, targetFolder: URL, targetIsLocal: Bool, info: any NSDraggingInfo) {
        if info.draggingSequenceNumber != seq {
            seq = info.draggingSequenceNumber; sameVolume = false
            let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            count = urls.count
            if let first = urls.first, source != nil {
                let mine = seq
                Task { [weak self] in
                    let same = await Task.detached { (try? DeviceVolumeResolver().volume(of: first)) == (try? DeviceVolumeResolver().volume(of: targetFolder)) }.value
                    guard let self, self.seq == mine else { return }
                    self.sameVolume = same
                    if self.arrow != nil { self.show(self.arrow.map { TransferArrow(from: $0.from, kind: self.kind(), count: $0.count, targetFolder: $0.targetFolder) }) }
                }
            }
        }
        show(TransferArrow.make(kind: kind(), count: count, source: source, target: target, targetFolder: targetFolder, targetIsLocalFolder: targetIsLocal))
    }

    /// Shift and right-drag ask; otherwise the same rule as the drop itself (`DropRules`).
    private func kind() -> ArrowKind {
        let f = NSEvent.modifierFlags
        if f.contains(.shift) || RightDrag.active { return .ask }
        return DropRules.operation(from: .otherPane, sameVolume: sameVolume, command: f.contains(.command), option: f.contains(.option)) == .move ? .move : .copy
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let a = arrow else { return }
        let x = dividerX(), y = bounds.midY, dir: CGFloat = a.pointsRight ? 1 : -1
        let from = NSPoint(x: x - 90 * dir, y: y), to = NSPoint(x: x + 90 * dir, y: y)
        let path = NSBezierPath()
        path.move(to: from)
        path.curve(to: to, controlPoint1: NSPoint(x: from.x + 40 * dir, y: y + 36), controlPoint2: NSPoint(x: to.x - 40 * dir, y: y + 36))
        path.lineWidth = 3; path.lineCapStyle = .round
        if a.dashed { path.setLineDash([8, 6], count: 2, phase: 0) }
        Theme.accent.setStroke(); path.stroke()
        let head = NSBezierPath()                                              // solid head at the target end, tilted with the curve
        head.move(to: to); head.line(to: NSPoint(x: to.x - 14 * dir, y: to.y + 10)); head.line(to: NSPoint(x: to.x - 14 * dir, y: to.y - 10)); head.close()
        Theme.accent.setFill(); head.fill()
        let key = a.kind == .move ? "arrow.move" : a.kind == .ask ? "arrow.ask" : "arrow.copy"
        let text = NSAttributedString(string: L(key, a.count, a.targetName), attributes: [.font: Theme.mono, .foregroundColor: NSColor.white])
        let size = text.size(), pill = NSRect(x: x - size.width / 2 - 8, y: y + 20, width: size.width + 16, height: size.height + 6)
        Theme.accent.setFill(); NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        text.draw(at: NSPoint(x: pill.minX + 8, y: pill.minY + 3))
    }
}

/// Window glue: pane sides, install, and the hooks the panes call (the panes hold the controller as `host`).
extension MainWindowController {
    func installArrow(in root: NSView) {
        arrowLayer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(arrowLayer)
        NSLayoutConstraint.activate([arrowLayer.topAnchor.constraint(equalTo: split.topAnchor), arrowLayer.bottomAnchor.constraint(equalTo: split.bottomAnchor),
                                     arrowLayer.leadingAnchor.constraint(equalTo: split.leadingAnchor), arrowLayer.trailingAnchor.constraint(equalTo: split.trailingAnchor)])
        arrowLayer.dividerX = { [weak self] in self?.left.view.frame.maxX ?? 0 }
    }

    func side(of p: PaneViewController) -> PaneSide { p === left ? .left : .right }
    private func isLocal(_ p: PaneViewController) -> Bool { p.remote == nil && p.zip == nil }

    /// `target` is the pane under the drag. The source is a pane of this window or nothing (Finder).
    func dragOver(_ target: PaneViewController, _ info: any NSDraggingInfo) {
        let src = (info.draggingSource as? PaneTableView)?.pane ?? (info.draggingSource as? ItemCanvas)?.pane
        let from = src.flatMap { $0 !== target && isLocal($0) ? side(of: $0) : nil }
        arrowLayer.dragOver(source: from, target: side(of: target), targetFolder: target.state.folder, targetIsLocal: isLocal(target), info: info)
    }
    func dragEnded() { arrowLayer.hide() }

    /// ⇧⌘C / ⇧⌘M between two local panes: the arrow waits for the review sheet.
    func arrowForTransfer(_ kind: OperationKind, _ count: Int) -> TransferArrow? {
        TransferArrow.make(kind: kind == .move ? .move : .copy, count: count, source: side(of: active), target: side(of: other),
                           targetFolder: other.state.folder, targetIsLocalFolder: isLocal(other) && isLocal(active))
    }
}

extension PaneTableView {
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { super.draggingExited(sender); pane?.host?.dragEnded() }
}
