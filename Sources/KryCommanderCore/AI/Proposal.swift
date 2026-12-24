import Foundation

public struct ProposalStep: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case newFolder, move, rename, trash }
    public enum Target: Sendable, Equatable { case existing(URL), ref(String) }
    public let id: Int, kind: Kind
    public let ref: String?                    // newFolder
    public let source: URL?, sourceMark: FileMark?
    public let folder: Target?                 // newFolder: parent; move: destination
    public let name: String?                   // newFolder / rename
    public let plannedPath: URL?               // newFolder: where it will exist
}

public struct Proposal: Sendable, Equatable {
    public let steps: [ProposalStep]
    public let refPaths: [String: URL]
}

public enum ProposalProblemCode: String, Sendable, Equatable, CaseIterable {
    case tooLarge, malformed, tooManyOperations, unknownField, unknownOp, missingField, unknownID, changed, outside
    case invalidName, exists, collision, intoItself, usedTwice, undefinedRef, duplicateRef, nested, noChange, notFolder
}
public struct ProposalProblem: Sendable, Equatable {
    public let index: Int?, code: ProposalProblemCode, detail: String
    public var localizationKey: String { "ai.problem.\(code.rawValue)" }
}
public struct ProposalProblems: Error, Sendable, Equatable {
    public var list: [ProposalProblem]
    public var more: Bool
}

/// M4-AC-06. All-or-nothing: either a fully valid `Proposal` or up to 20 problems; nothing is ever partially accepted.
public struct ProposalValidator: Sendable {
    public static let maxOperations = 500, maxBytes = 512 * 1024, maxProblems = 20
    let roots: ApprovedRoots
    public init(roots: ApprovedRoots) { self.roots = roots }

    private static let allowed: [String: Set<String>] = [
        "new_folder": ["op", "ref", "parent", "name"], "move": ["op", "source", "to"],
        "rename": ["op", "source", "name"], "trash": ["op", "source"],
    ]
    private static let refShape = try! NSRegularExpression(pattern: "^[A-Za-z][A-Za-z0-9_]{0,31}$")

    public func validate(_ raw: Data, files: FileIDTable) -> Result<Proposal, ProposalProblems> {
        var v = Run(roots: roots, files: files)
        v.go(raw)
        return v.problems.isEmpty ? .success(Proposal(steps: v.steps, refPaths: v.refs))
                                  : .failure(ProposalProblems(list: Array(v.problems.prefix(Self.maxProblems)), more: v.problems.count > Self.maxProblems))
    }

    private struct Run {
        let roots: ApprovedRoots, files: FileIDTable
        var problems: [ProposalProblem] = [], steps: [ProposalStep] = []
        var refs: [String: URL] = [:]
        var used = Set<String>(), sourcePaths: [(Int, String)] = [], destPaths: [(Int, String)] = []
        var planned: [String: Set<String>] = [:], listing: [String: Set<String>] = [:]

        mutating func bad(_ i: Int?, _ c: ProposalProblemCode, _ d: String = "") {
            if problems.count <= ProposalValidator.maxProblems { problems.append(ProposalProblem(index: i, code: c, detail: d)) }
        }

        mutating func go(_ raw: Data) {
            guard raw.count <= ProposalValidator.maxBytes else { return bad(nil, .tooLarge) }
            guard !jsonNestingExceeds(raw, 8), let top = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
                  let ops = top["operations"] as? [Any] else { return bad(nil, .malformed) }
            if let extra = top.keys.first(where: { $0 != "operations" }) { return bad(nil, .unknownField, extra) }
            guard ops.count <= ProposalValidator.maxOperations else { return bad(nil, .tooManyOperations, String(ops.count)) }
            if ops.isEmpty { return bad(nil, .malformed) }
            for (i, o) in ops.enumerated() { op(i, o) }
            crossChecks()
        }

        mutating func str(_ d: [String: Any], _ k: String, _ i: Int) -> String? {
            guard let s = d[k] as? String, !s.isEmpty else { bad(i, .missingField, k); return nil }
            return s
        }

        mutating func op(_ i: Int, _ o: Any) {
            guard let d = o as? [String: Any], let name = d["op"] as? String, let allowed = ProposalValidator.allowed[name] else {
                return bad(i, .unknownOp)
            }
            if let extra = d.keys.sorted().first(where: { !allowed.contains($0) }) { return bad(i, .unknownField, extra) }
            switch name {
            case "new_folder":
                guard let ref = str(d, "ref", i), let parent = str(d, "parent", i), let n = str(d, "name", i) else { return }
                guard ProposalValidator.refShape.firstMatch(in: ref, range: NSRange(ref.startIndex..., in: ref)) != nil else { return bad(i, .malformed, "ref") }
                guard refs[ref] == nil else { return bad(i, .duplicateRef, ref) }
                guard let (dir, target) = folder(parent, i), checkName(n, in: dir, excluding: nil, i) else { return }
                let path = dir.appendingPathComponent(n)
                refs[ref] = path; destPaths.append((i, dir.path))
                steps.append(ProposalStep(id: i, kind: .newFolder, ref: ref, source: nil, sourceMark: nil, folder: target, name: n, plannedPath: path))
            case "move":
                guard let s = str(d, "source", i), let to = str(d, "to", i) else { return }
                guard let (src, mark) = source(s, i), let (dir, target) = folder(to, i) else { return }
                if dir.path == src.path || dir.path.hasPrefix(src.path + "/") { return bad(i, .intoItself, src.path) }
                if src.deletingLastPathComponent().path == dir.path { return bad(i, .noChange, src.path) }
                guard checkName(src.lastPathComponent, in: dir, excluding: nil, i) else { return }
                destPaths.append((i, dir.path))
                steps.append(ProposalStep(id: i, kind: .move, ref: nil, source: src, sourceMark: mark, folder: target, name: nil, plannedPath: nil))
            case "rename":
                guard let s = str(d, "source", i), let n = str(d, "name", i), let (src, mark) = source(s, i) else { return }
                if n == src.lastPathComponent { return bad(i, .noChange, n) }
                guard checkName(n, in: src.deletingLastPathComponent(), excluding: src.lastPathComponent, i) else { return }
                steps.append(ProposalStep(id: i, kind: .rename, ref: nil, source: src, sourceMark: mark, folder: nil, name: n, plannedPath: nil))
            default:
                guard let s = str(d, "source", i), let (src, mark) = source(s, i) else { return }
                steps.append(ProposalStep(id: i, kind: .trash, ref: nil, source: src, sourceMark: mark, folder: nil, name: nil, plannedPath: nil))
            }
        }

        /// A run-scoped id whose file is still the one that was listed (same mark) and still inside the roots.
        mutating func source(_ id: String, _ i: Int) -> (URL, FileMark)? {
            guard let e = files.lookup(id) else { bad(i, .unknownID, id); return nil }
            guard let real = roots.resolve(e.url.path), !roots.isRoot(real) else { bad(i, .outside, e.url.path); return nil }
            guard (try? FileInfo.read(real))?.mark == e.mark else { bad(i, .changed, real.path); return nil }
            guard used.insert(id).inserted else { bad(i, .usedTwice, id); return nil }
            sourcePaths.append((i, real.path))
            return (real, e.mark)
        }

        /// Existing folder id or a `ref` defined by an earlier new_folder.
        mutating func folder(_ s: String, _ i: Int) -> (URL, ProposalStep.Target)? {
            if let p = refs[s] { return (p, .ref(s)) }
            guard let e = files.lookup(s) else {
                let isRef = ProposalValidator.refShape.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
                bad(i, isRef ? .undefinedRef : .unknownID, s)
                return nil
            }
            guard e.isDirectory else { bad(i, .notFolder, s); return nil }
            guard let real = roots.resolve(e.url.path) else { bad(i, .outside, e.url.path); return nil }
            // A folder's mtime changes when its contents change, so only its identity (device + inode) must still match.
            guard let info = try? FileInfo.read(real), info.kind == .directory,
                  info.mark.inode == e.mark.inode, info.mark.device == e.mark.device else { bad(i, .changed, real.path); return nil }
            return (real, .existing(real))
        }

        /// Validates `n` for `dir` (M1-AC-16) against the disk (`exists`) and this proposal's other targets (`collision`).
        mutating func checkName(_ n: String, in dir: URL, excluding: String?, _ i: Int) -> Bool {
            do throws(CoreError) { try Naming.validate(n, existing: []) } catch { bad(i, .invalidName, n); return false }
            guard roots.contains(dir.appendingPathComponent(n)) else { bad(i, .outside, dir.appendingPathComponent(n).path); return false }
            let key = dir.path
            if listing[key] == nil { listing[key] = Set((try? FileManager().contentsOfDirectory(atPath: key)) ?? []) }
            var disk = listing[key]!; if let x = excluding { disk.remove(x) }
            let f = FileInfo.fold(n)
            if disk.contains(where: { FileInfo.fold($0) == f }) { bad(i, .exists, n); return false }
            if planned[key, default: []].contains(f) { bad(i, .collision, n); return false }
            planned[key, default: []].insert(f)
            return true
        }

        /// Items whose path changes may not be parents of, or nested under, each other: later steps would point at stale paths.
        mutating func crossChecks() {
            for (i, a) in sourcePaths {
                for (j, b) in sourcePaths where i != j && a.hasPrefix(b + "/") { bad(i, .nested, a) }
                for (j, d) in destPaths where i != j && (d == a || d.hasPrefix(a + "/")) { bad(j, .nested, d) }
            }
        }
    }
}
