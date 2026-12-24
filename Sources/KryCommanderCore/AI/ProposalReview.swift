import Foundation

/// M4-AC-07. The user's view of a validated proposal: `trash` rows start unchecked, the rest checked.
/// Unchecking a `new_folder` disables every row that needs it (moves into it, folders inside it), transitively.
public struct ProposalReview: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public let step: ProposalStep
        public var checked: Bool
        public var enabled: Bool
        public var id: Int { step.id }
    }
    public enum Group: Sendable, Equatable { case newFolders, moves, renames, trash }

    public private(set) var rows: [Row]
    private let refPaths: [String: URL]

    public init(_ p: Proposal) {
        refPaths = p.refPaths
        rows = p.steps.map { Row(step: $0, checked: $0.kind != .trash, enabled: true) }
    }

    public func rows(in g: Group) -> [Row] {
        rows.filter { r in
            switch (g, r.step.kind) {
            case (.newFolders, .newFolder), (.moves, .move), (.renames, .rename), (.trash, .trash): true
            default: false
            }
        }
    }

    public mutating func toggle(_ id: Int) {
        guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].enabled else { return }
        rows[i].checked.toggle()
        refreshEnabled()
    }

    private mutating func refreshEnabled() {
        var live = Set<String>()            // refs whose folder will be created
        for i in rows.indices {             // steps are in definition order: a ref is always defined before use
            var ok = true
            if case .ref(let r)? = rows[i].step.folder { ok = live.contains(r) }
            rows[i].enabled = ok
            if rows[i].step.kind == .newFolder, ok && rows[i].checked, let r = rows[i].step.ref { live.insert(r) }
        }
    }

    /// Folder a new_folder/move row targets, for display (refs resolve to their planned path).
    public func folderPath(of s: ProposalStep) -> String? {
        switch s.folder {
        case .existing(let u)?: u.path
        case .ref(let r)?: refPaths[r]?.path
        case nil: nil
        }
    }

    /// Checked and enabled steps in proposal order; `ref` targets are replaced by their planned folder path.
    public func selectedSteps() -> [ProposalStep] {
        rows.filter { $0.checked && $0.enabled }.map { r in
            let s = r.step
            guard case .ref(let name)? = s.folder, let url = refPaths[name] else { return s }
            return ProposalStep(id: s.id, kind: s.kind, ref: s.ref, source: s.source, sourceMark: s.sourceMark,
                                folder: .existing(url), name: s.name, plannedPath: s.plannedPath)
        }
    }
}
