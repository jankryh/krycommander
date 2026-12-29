import Foundation

public enum PaneSide: Sendable { case left, right }
/// `ask` = a Shift- or right-button drag: the drop will ask Copy or Move.
public enum ArrowKind: Sendable { case copy, move, ask }

/// The copy/move direction arrow across the pane divider (1.7). Decides whether it shows, its direction, kind and label parts.
/// No drawing and no AppKit: `TransferArrowView` draws what this says.
public struct TransferArrow: Sendable, Equatable {
    public let from: PaneSide, kind: ArrowKind, count: Int, targetFolder: URL
    public init(from: PaneSide, kind: ArrowKind, count: Int, targetFolder: URL) {
        self.from = from; self.kind = kind; self.count = count; self.targetFolder = targetFolder
    }
    public var pointsRight: Bool { from == .left }
    public var dashed: Bool { kind == .move }

    /// Last path component, `/` for the root, middle-truncated to 32 characters.
    public var targetName: String {
        let n = targetFolder.standardizedFileURL.path == "/" ? "/" : targetFolder.lastPathComponent
        guard n.count > 32 else { return n }
        return String(n.prefix(15)) + "…" + String(n.suffix(16))
    }

    /// nil when there is no pane pair to show (source nil = Finder), source == target, nothing is dragged,
    /// or the target is an SFTP or archive pane.
    public static func make(kind: ArrowKind, count: Int, source: PaneSide?, target: PaneSide,
                            targetFolder: URL, targetIsLocalFolder: Bool) -> TransferArrow? {
        guard let source, source != target, count > 0, targetIsLocalFolder else { return nil }
        return TransferArrow(from: source, kind: kind, count: count, targetFolder: targetFolder)
    }

    /// The arrow for a review sheet: only a copy or move into this arrow's target folder; it takes the plan's kind and item count.
    public func matching(_ plan: OperationPlan) -> TransferArrow? {
        guard plan.kind == .copy || plan.kind == .move, let d = plan.destinationFolder,
              d.standardizedFileURL.path == targetFolder.standardizedFileURL.path else { return nil }
        return TransferArrow(from: from, kind: plan.kind == .move ? .move : .copy, count: plan.topLevel.count, targetFolder: targetFolder)
    }
}
