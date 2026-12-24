import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct FileIdentityTests {
    @Test("M1-AC-35 alias of the destination folder (symlink) is a self-copy; replaceAll plans keepBoth, Trash empty")
    func symlinkAlias() async throws {
        let t = try TempDir.make(["d/a.txt": .file("A"), "d/sub/x": .file("X")])
        try FileManager.default.createSymbolicLink(atPath: t.path("link").path, withDestinationPath: t.path("d").path)
        #expect(FileIdentity.isSelfCopy(source: t.path("d/a.txt"), into: t.path("link")))
        let tr = FolderTrash(root: t.url)
        for src in ["d/a.txt", "d/sub"] {
            let p = try Planner().copy([t.path(src)], into: t.path("link"), policy: .replaceAll)
            #expect(p.nodes.first?.destination.lastPathComponent.contains(" 2") == true)
            _ = await Executor(trash: tr).run(p) { _ in }
        }
        #expect(t.read("d/a.txt") == "A" && t.read("d/a 2.txt") == "A" && t.read("d/sub/x") == "X" && t.read("d/sub 2/x") == "X")
        #expect(tr.calls.flatMap { $0 }.isEmpty)
    }

    @Test("M1-AC-35 two different path strings to the same inode (simulated case-folding) are the same; a sibling is not")
    func foldedPaths() throws {
        let t = try TempDir.make(["d/sub/x": .file("X"), "e/sub/x": .file("X")])
        let fold: (URL) -> FileID? = { u in
            FileIdentity.read(URL(fileURLWithPath: u.pathComponents.map { $0 == "D" ? "d" : $0 }.joined(separator: "/").replacingOccurrences(of: "//", with: "/")))
        }
        let upper = t.url.appendingPathComponent("D")
        #expect(upper.path != t.path("d").path)
        #expect(FileIdentity.isSelfCopy(source: t.path("d/sub"), into: upper, as: nil, identity: fold))
        #expect(!FileIdentity.isSelfCopy(source: t.path("d/sub"), into: t.path("e"), as: nil, identity: fold))
        #expect(!FileIdentity.isSelfCopy(source: t.path("d/sub"), into: upper, as: "other", identity: fold))
    }

    /// Two real folders; the fake makes `e` an alias (same inode) of `d`, as a case-insensitive FS would.
    private func aliasPlanner(_ t: TempDir) -> Planner {
        let map: [String: String] = ["e": "d", "e/a.txt": "d/a.txt", "e/sub": "d/sub"]
        let root = t.url.standardizedFileURL.path + "/"
        var p = Planner()
        p.identity = { u in
            let rel = u.standardizedFileURL.path.replacingOccurrences(of: root, with: "")
            return FileIdentity.read(map[rel].map { t.path($0) } ?? u)
        }
        return p
    }
    private func aliasTree() throws -> TempDir {
        try TempDir.make(["d/a.txt": .file("A"), "d/sub/x": .file("X"), "e/a.txt": .file("A"), "e/sub/x": .file("X")])
    }

    @Test("M1-AC-35 planner: file copied into a case-alias of its folder (replaceAll) is keep-both, Trash empty, source intact")
    func plannerAliasFile() async throws {
        let t = try aliasTree()
        let plan = try aliasPlanner(t).copy([t.path("d/a.txt")], into: t.path("e"), policy: .replaceAll)
        #expect(plan.nodes.first?.resolution == .rename(to: "a 2.txt"))
        let tr = FolderTrash(root: t.url)
        _ = await Executor(trash: tr).run(plan) { _ in }
        #expect(tr.calls.flatMap { $0 }.isEmpty && t.read("d/a.txt") == "A")
    }

    @Test("M1-AC-35 planner/resolver: folder copied into a case-alias of its parent becomes `sub 2`, never a merge")
    func plannerAliasFolder() throws {
        let t = try aliasTree()
        for policy in [ConflictPolicy.replaceAll, .keepBoth] {
            let plan = try aliasPlanner(t).copy([t.path("d/sub")], into: t.path("e"), policy: policy)
            #expect(plan.nodes.first?.resolution == .rename(to: "sub 2"))
            #expect(!plan.nodes.contains { $0.resolution == .merge })
        }
    }

    @Test("M1-AC-35 planner: stopOnConflict into a case-alias of the own folder asks (selfTarget)")
    func plannerAliasStop() throws {
        let t = try aliasTree()
        #expect(throws: CoreError.selfTarget("a 2.txt")) {
            try aliasPlanner(t).copy([t.path("d/a.txt")], into: t.path("e"), policy: .stopOnConflict)
        }
    }

    @Test("M1-AC-35 planner: copy/move a folder into a case-alias of its own descendant is refused (destinationInsideSource)")
    func aliasDescendantRefused() throws {
        let t = try aliasTree()
        for policy in [ConflictPolicy.replaceAll, .keepBoth, .stopOnConflict] {
            #expect(throws: CoreError.self) {
                try aliasPlanner(t).copy([t.path("d")], into: t.path("e/sub"), policy: policy)
            }
            #expect(throws: CoreError.self) {
                try aliasPlanner(t).move([t.path("d")], into: t.path("e/sub"), policy: policy)
            }
        }
        do { _ = try aliasPlanner(t).copy([t.path("d")], into: t.path("e/sub"), policy: .keepBoth) }
        catch { guard case .destinationInsideSource = error else { Issue.record("wrong error \(error)"); return } }
    }

    @Test("M1-AC-35 planner: move into a case-alias of the own folder is noOp, not a keep-both rename")
    func aliasMoveNoOp() throws {
        let t = try aliasTree()
        #expect(throws: CoreError.noOp) {
            try aliasPlanner(t).move([t.path("d/a.txt")], into: t.path("e"), policy: .keepBoth)
        }
    }

    @Test("M1-AC-35 hard link in another folder is a different entry, not self: replaceAll replaces it, content survives")
    func hardLinkIsNotSelf() async throws {
        let t = try TempDir.make(["d/a.txt": .file("A"), "e/": .folder])
        #expect(link(t.path("d/a.txt").path, t.path("e/a.txt").path) == 0)
        #expect(!FileIdentity.isSelfCopy(source: t.path("d/a.txt"), into: t.path("e")))
        let tr = FolderTrash(root: t.url)
        let plan = try Planner().copy([t.path("d/a.txt")], into: t.path("e"), policy: .replaceAll)
        guard case .replace = plan.nodes.first?.resolution else { Issue.record("expected replace"); return }
        _ = await Executor(trash: tr).run(plan) { _ in }
        #expect(tr.calls.flatMap { $0 }.count == 1 && t.read("e/a.txt") == "A" && t.read("d/a.txt") == "A")
    }
}
