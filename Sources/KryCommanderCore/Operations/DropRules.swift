import Foundation

/// Decides what a drop or paste does (M1-AC-25/26). Pure, so the app only forwards modifier flags.
public enum DropRules {
    public enum Source: Sendable { case otherPane, finder }

    public static func operation(from source: Source, sameVolume: Bool, command: Bool, option: Bool) -> OperationKind {
        switch source {
        case .finder: return command && !option ? .move : .copy                     // Copy default, Cmd = Move
        case .otherPane: return option ? .copy : (sameVolume ? .move : .copy)       // Option forces Copy
        }
    }

    /// Builds the plan the review sheet shows for a drop/paste.
    /// A drop onto a browsed archive is only possible for ZIP; every other format is read-only (ADR 0008).
    public static func acceptsDrop(ontoArchive archive: URL) -> Bool { ArchiveFormat.detect(archive)?.isReadOnly == false }

    public static func plan(_ kind: OperationKind, _ sources: [URL], into folder: URL, policy: ConflictPolicy = .skip,
                            planner: Planner = Planner()) throws(CoreError) -> OperationPlan {
        kind == .move ? try planner.move(sources, into: folder, policy: policy)
                      : try planner.copy(sources, into: folder, policy: policy)
    }
}
