import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct ConflictTests {
    let planner = Planner()
    func run(_ t: TempDir, _ plan: OperationPlan, trash: FolderTrash? = nil) async -> (Outcome, FolderTrash) {
        let tr = trash ?? FolderTrash(root: t.url)
        return (await Executor(trash: tr).run(plan) { _ in }, tr)
    }

    @Test("M1-AC-12 skip leaves destination byte-identical")
    func skip() async throws {
        let t = try TempDir.make(["s/a": .file("NEW", modified: tNew), "d/a": .file("OLD", modified: tOld)])
        let p = try planner.copy([t.path("s/a")], into: t.path("d"), policy: .skip)
        #expect(p.topLevel[0].resolution == .skip && p.totals == Totals())
        let (o, _) = await run(t, p)
        #expect(o.status == .completed && t.read("d/a") == "OLD" && o.skipped == [t.path("d/a")])
    }

    @Test("M1-AC-12 replaceOlder: strictly newer replaces via Trash; equal/older skipped")
    func replaceOlder() async throws {
        let t = try TempDir.make(["s/n": .file("NEW", modified: tNew), "s/same": .file("S", modified: tMid),
                                  "s/old": .file("OLDER", modified: tOld),
                                  "d/n": .file("o", modified: tOld), "d/same": .file("D", modified: tMid),
                                  "d/old": .file("D2", modified: tNew)])
        let p = try planner.copy([t.path("s/n"), t.path("s/same"), t.path("s/old")], into: t.path("d"), policy: .replaceOlder)
        let (o, tr) = await run(t, p)
        #expect(t.read("d/n") == "NEW" && t.read("d/same") == "D" && t.read("d/old") == "D2")
        #expect(tr.calls.flatMap { $0 } == [t.path("d/n")] && t.read(".Trash/n") == "o")
        #expect(o.replaced == [t.path("d/n")])
    }

    @Test("M1-AC-12 keepBoth: unique names, also against other planned targets and case variants")
    func keepBoth() async throws {
        let t = try TempDir.make(["s1/a.txt": .file("1"), "s2/A.TXT": .file("2"), "s3/a.txt": .file("3"),
                                  "d/a.txt": .file("0"), "d/a 2.txt": .file("x")])
        let p = try planner.copy([t.path("s1/a.txt"), t.path("s2/A.TXT"), t.path("s3/a.txt")], into: t.path("d"), policy: .keepBoth)
        let names = p.topLevel.map(\.destination.lastPathComponent)
        #expect(names == ["a 3.txt", "A 4.TXT", "a 5.txt"])
        let (o, _) = await run(t, p)
        #expect(o.status == .completed && t.read("d/a.txt") == "0" && t.read("d/a 3.txt") == "1" && t.read("d/a 5.txt") == "3")
    }

    @Test("M1-AC-13 folder merge applies policy to nested files; others untouched")
    func merge() async throws {
        let t = try TempDir.make(["s/dir/same": .file("S", modified: tOld), "s/dir/newer": .file("N", modified: tNew),
                                  "s/dir/fresh": .file("F"),
                                  "d/dir/same": .file("D", modified: tMid), "d/dir/newer": .file("O", modified: tOld),
                                  "d/dir/extra": .file("E")])
        let p = try planner.copy([t.path("s/dir")], into: t.path("d"), policy: .replaceOlder)
        #expect(p.topLevel[0].resolution == .merge)
        let (o, _) = await run(t, p)
        #expect(o.status == .completed && t.read("d/dir/same") == "D" && t.read("d/dir/newer") == "N")
        #expect(t.read("d/dir/fresh") == "F" && t.read("d/dir/extra") == "E")
    }

    @Test("M1-AC-13 type mismatch per policy; destination symlink fails; stopOnConflict fails")
    func mismatchSymlinkStop() throws {
        let t = try TempDir.make(["s/x": .file("f"), "d/x/inner": .file("i"), "s2/l": .file("f"), "d2/real": .file("r"),
                                  "d2/l": .symlink("real")])
        let x = t.path("d/x").path
        #expect(try planner.copy([t.path("s/x")], into: t.path("d"), policy: .skip).topLevel[0].resolution == .skip)
        #expect(throws: CoreError.typeMismatch(x)) { try planner.copy([t.path("s/x")], into: t.path("d"), policy: .replaceOlder) }
        let kb = try planner.copy([t.path("s/x")], into: t.path("d"), policy: .keepBoth)
        #expect(kb.topLevel[0].destination.lastPathComponent == "x 2")
        for pol in [ConflictPolicy.skip, .replaceOlder, .replaceAll, .keepBoth, .stopOnConflict] {
            #expect(throws: CoreError.symlinkAtDestination(t.path("d2/l").path)) {
                try planner.copy([t.path("s2/l")], into: t.path("d2"), policy: pol)
            }
        }
        #expect(throws: CoreError.conflictExists(x)) { try planner.copy([t.path("s/x")], into: t.path("d"), policy: .stopOnConflict) }
    }

    @Test("M1-AC-30 replaceAll replaces regardless of mtime via Trash, merges folders, warns about newer")
    func replaceAll() async throws {
        let t = try TempDir.make(["s/a": .file("SRC-A", modified: tOld), "s/b": .file("SRC-B", modified: tNew),
                                  "s/dir/n": .file("SRC-N", modified: tOld),
                                  "d/a": .file("DST-A", modified: tNew), "d/b": .file("DST-B", modified: tOld),
                                  "d/dir/n": .file("DST-N", modified: tMid), "d/dir/keep": .file("K")])
        let p = try planner.copy([t.path("s/a"), t.path("s/b"), t.path("s/dir")], into: t.path("d"), policy: .replaceAll)
        #expect(p.newerReplacedCount == 2)             // d/a and d/dir/n are newer than their sources
        #expect(p.conflicts.count == 4 && p.conflictExamples.count == 4)
        let (o, tr) = await run(t, p)
        #expect(o.status == .completed && t.read("d/a") == "SRC-A" && t.read("d/b") == "SRC-B" && t.read("d/dir/n") == "SRC-N")
        #expect(t.read("d/dir/keep") == "K" && tr.calls.flatMap { $0 }.count == 3)
        #expect(t.read(".Trash/a") == "DST-A")
        // The review sheet needs no warning when nothing newer is replaced.
        let t2 = try TempDir.make(["s/a": .file("N", modified: tNew), "d/a": .file("O", modified: tOld)])
        #expect(try planner.copy([t2.path("s/a")], into: t2.path("d"), policy: .replaceAll).newerReplacedCount == 0)
    }

    @Test("M1-AC-30 replaceAll: type mismatch and symlink fail planning")
    func replaceAllFails() throws {
        let t = try TempDir.make(["s/x": .file("f"), "d/x/i": .file("i")])
        #expect(throws: CoreError.typeMismatch(t.path("d/x").path)) { try planner.copy([t.path("s/x")], into: t.path("d"), policy: .replaceAll) }
    }

    @Test("M1-AC-12 replace failure in Trash aborts that file without truncating it")
    func replaceTrashFails() async throws {
        let t = try TempDir.make(["s/a": .file("NEW", modified: tNew), "d/a": .file("OLD", modified: tOld)])
        let p = try planner.copy([t.path("s/a")], into: t.path("d"), policy: .replaceOlder)
        let (o, _) = await run(t, p, trash: FolderTrash(root: t.url, failing: [t.path("d/a").path]))
        #expect(o.status == .completed && o.failures.count == 1 && t.read("d/a") == "OLD")
    }
}

@Suite struct SelfTargetTests {
    let planner = Planner()

    @Test("M1-AC-11 copy onto itself never trashes or replaces the source, any policy",
          arguments: [ConflictPolicy.skip, .replaceOlder, .replaceAll, .keepBoth, .stopOnConflict])
    func copyOntoItself(policy: ConflictPolicy) async throws {
        guard policy != .stopOnConflict else { return }   // asks instead: M1-AC-34 below
        let t = try TempDir.make(["d/a.txt": .file("A")])
        let tr = FolderTrash(root: t.url)
        let p = try planner.copy([t.path("d/a.txt")], into: t.path("d"), policy: policy)
        _ = await Executor(trash: tr).run(p) { _ in }
        #expect(t.read("d/a.txt") == "A" && t.read("d/a 2.txt") == "A")
        #expect(tr.calls.flatMap { $0 }.isEmpty)
    }

    @Test("M1-AC-11 folder copied into its own parent becomes a sibling 'sub 2', never merges into itself",
          arguments: [ConflictPolicy.skip, .replaceOlder, .replaceAll, .keepBoth])
    func folderSelfCopy(policy: ConflictPolicy) async throws {
        let t = try TempDir.make(["d/sub/x": .file("X"), "d/sub/n/y": .file("Y")])
        let tr = FolderTrash(root: t.url)
        let p = try planner.copy([t.path("d/sub")], into: t.path("d"), policy: policy)
        #expect(p.nodes.first?.destination.lastPathComponent == "sub 2")
        _ = await Executor(trash: tr).run(p) { _ in }
        #expect(t.read("d/sub 2/x") == "X" && t.read("d/sub 2/n/y") == "Y")
        #expect(t.read("d/sub/x") == "X" && t.read("d/sub/n/y") == "Y")
        #expect(!FileManager().fileExists(atPath: t.path("d/sub/x 2").path))
        #expect(!FileManager().fileExists(atPath: t.path("d/sub/sub 2").path))
        #expect(tr.calls.flatMap { $0 }.isEmpty)
    }

    @Test("M1-AC-34 stopOnConflict + same-folder copy asks with the suggested name; nothing runs")
    func selfCopyAsks() throws {
        let t = try TempDir.make(["d/a.txt": .file("A")])
        #expect(throws: CoreError.selfTarget("a 2.txt")) {
            try planner.copy([t.path("d/a.txt")], into: t.path("d"), policy: .stopOnConflict)
        }
        #expect(t.read("d/a.txt") == "A" && !FileManager().fileExists(atPath: t.path("d/a 2.txt").path))
    }

    @Test("M1-AC-34 re-plan with a chosen name copies to it; trash untouched")
    func selfCopyRenamed() async throws {
        let t = try TempDir.make(["d/a.txt": .file("A")])
        let tr = FolderTrash(root: t.url)
        let p = try planner.copy(t.path("d/a.txt"), intoItsFolderAs: "b.txt")
        _ = await Executor(trash: tr).run(p) { _ in }
        #expect(t.read("d/a.txt") == "A" && t.read("d/b.txt") == "A" && tr.calls.flatMap { $0 }.isEmpty)
    }

    @Test("M1-AC-34 invalid or existing chosen name is refused", arguments: ["", "x/y", " a", "A.TXT", "a.txt", "c.txt"])
    func selfCopyBadName(name: String) throws {
        let t = try TempDir.make(["d/a.txt": .file("A"), "d/c.txt": .file("C")])
        #expect(throws: CoreError.self) { try planner.copy(t.path("d/a.txt"), intoItsFolderAs: name) }
    }

    @Test("M1-AC-11 move into own parent is a no-op under every policy",
          arguments: [ConflictPolicy.skip, .replaceOlder, .replaceAll, .keepBoth, .stopOnConflict])
    func moveOntoItself(policy: ConflictPolicy) throws {
        let t = try TempDir.make(["d/a.txt": .file("A")])
        #expect(throws: CoreError.noOp) { try planner.move([t.path("d/a.txt")], into: t.path("d"), policy: policy) }
        #expect(t.read("d/a.txt") == "A")
    }

    @Test("M1-AC-12 keepBoth planning of 1k files into a folder holding them is fast")
    func keepBothScales() throws {
        let t = try TempDir.make()
        for i in 0..<1000 { try t.add("s/f\(i).txt", .file("x")); try t.add("d/f\(i).txt", .file("y")) }
        let start = Date()   // the 10 s bound only catches a hang; scaling itself is checked by the ratio test below
        let p = try planner.copy([t.path("s")], into: t.path("d"), policy: .keepBoth)
        #expect(p.nodes.count == 1001)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test("M1-AC-12 keepBoth planning of N flat top-level conflicting sources scales linearly")
    func keepBothTopLevelScales() throws {
        func run(_ n: Int) throws -> Double {
            let t = try TempDir.make()
            for i in 0..<n { try t.add("s/f\(i).txt", .file("x")); try t.add("d/f\(i).txt", .file("y")) }
            let srcs = (0..<n).map { t.path("s/f\($0).txt") }
            let start = Date()
            let p = try planner.copy(srcs, into: t.path("d"), policy: .keepBoth)
            #expect(p.nodes.count == n)
            let secs = Date().timeIntervalSince(start)
            print("TIMING flat \(n): \(secs)s")
            return secs
        }
        _ = try run(200)   // warm-up
        let small = try run(2000), big = try run(8000)
        // 4x the input: linear ~4x, quadratic ~16x. Generous bounds against podman noise.
        #expect(big < 30)
        #expect(big < max(small, 0.2) * 10)
    }

    @Test("M1-AC-18 validate rejects blank, padded and multiline names; cloneName guards empty")
    func nameEdges() {
        for bad in [" ", "a ", " a", "a\n", "\n"] { #expect(throws: CoreError.self) { try Naming.validate(bad, existing: []) } }
        #expect(Naming.cloneName("", existing: []) == "copy")
        #expect(Naming.cloneName("a.tar.gz", existing: []) == "a.tar copy.gz")
    }
}
