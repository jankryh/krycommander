import Foundation

public enum SyncMode: String, Sendable, CaseIterable { case updateBoth, mirrorLeftToRight, mirrorRightToLeft }
public enum SyncDirection: String, Sendable { case toRight, toLeft, equal, skip, trash }

/// Turns a compare result into reviewed plans. Plans nothing itself on disk: execution is the queue's job.
/// Nothing is ever deleted: removals are Trash plans, replaced files go to the Trash first (`.replace`).
public enum SyncPlanner {
    public static func defaultDirection(_ row: CompareRow, mode: SyncMode) -> SyncDirection {
        switch row.status {
        case .equal: return .equal
        case .typeConflict: return .skip
        case .leftOnly: return mode == .mirrorRightToLeft ? .trash : .toRight
        case .rightOnly: return mode == .mirrorLeftToRight ? .trash : .toLeft
        case .different:
            switch mode {
            case .mirrorLeftToRight: return .toRight
            case .mirrorRightToLeft: return .toLeft
            case .updateBoth:
                guard let l = row.left?.modified, let r = row.right?.modified, l != r else { return .skip }
                return l > r ? .toRight : .toLeft
            }
        }
    }

    public static func allowedDirections(_ row: CompareRow, mode: SyncMode) -> [SyncDirection] {
        switch row.status {
        case .equal: return [.equal, .skip]
        case .typeConflict: return [.skip]
        case .different: return [.toRight, .toLeft, .skip]
        case .leftOnly: return [.toRight] + (mode == .mirrorRightToLeft ? [.trash] : []) + [.skip]
        case .rightOnly: return [.toLeft] + (mode == .mirrorLeftToRight ? [.trash] : []) + [.skip]
        }
    }

    /// Up to three plans in run order: copy left → right, copy right → left, trash. Only visible rows count.
    /// `.noOp` when there is nothing to do.
    public static func plans(_ result: CompareResult, planner: Planner = Planner()) throws(CoreError) -> [OperationPlan] {
        var toRight: [(source: URL, folder: URL)] = [], toLeft: [(source: URL, folder: URL)] = [], trash: [URL] = []
        for row in result.visibleRows {
            let rel = row.relativePath.lastIndex(of: "/").map { String(row.relativePath[..<$0]) } ?? ""   // NSString crashes on Linux for a bare name
            func folder(_ root: URL) -> URL { rel.isEmpty ? root : root.appendingPathComponent(rel) }
            switch result.direction(of: row) {
            case .toRight: if let l = row.left { toRight.append((l.url, folder(result.right))) }
            case .toLeft: if let r = row.right { toLeft.append((r.url, folder(result.left))) }
            case .trash: if let u = (row.left ?? row.right)?.url { trash.append(u) }
            case .equal, .skip: break
            }
        }
        var plans: [OperationPlan] = []
        if !toRight.isEmpty { plans.append(try planner.copy(pairs: toRight, root: result.right, policy: .replaceAll)) }
        if !toLeft.isEmpty { plans.append(try planner.copy(pairs: toLeft, root: result.left, policy: .replaceAll)) }
        if !trash.isEmpty { plans.append(try planner.trash(trash)) }
        if plans.isEmpty { throw .noOp }
        return plans
    }

    /// What Apply does, from the same rows and directions `plans` uses (visible rows only).
    public static func summary(_ result: CompareResult) -> SyncSummary {
        var s = SyncSummary()
        for row in result.visibleRows {
            switch result.direction(of: row) {
            case .toRight: if let l = row.left { s.toRight.add(l) }
            case .toLeft: if let r = row.right { s.toLeft.add(r) }
            case .trash: if let t = row.left ?? row.right { s.trash.add(t) }
            case .equal, .skip: break
            }
        }
        return s
    }
}

public struct SyncSummary: Sendable, Equatable {
    public struct Totals: Sendable, Equatable {
        public var rows = 0, files = 0, folders = 0
        public var bytes: Int64 = 0
        mutating func add(_ s: CompareSide) { rows += 1; files += s.items; bytes += s.size; if s.kind == .directory { folders += 1 } }
    }
    public var toRight = Totals(), toLeft = Totals(), trash = Totals()
    public init() {}
    /// The N of "Apply N changes": one per row that is copied or trashed.
    public var changes: Int { toRight.rows + toLeft.rows + trash.rows }
}

/// Count word form: English one/other, Czech 1 / 2-4 / 5+ (`many` = other).
public enum PluralForm: Sendable {
    case one, few, many
    public static func of(_ n: Int, czech: Bool) -> PluralForm {
        if n == 1 { return .one }
        return czech && (2...4).contains(n) ? .few : .many
    }
}
