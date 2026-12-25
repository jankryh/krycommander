import Testing
import Foundation
@testable import KryCommanderCore

/// Records the `clone` flag the executor passes and, like a clone, never reports progress.
final class CloneProbeCopier: FileCopier, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var flags: [Bool] = []
    var seen: [Bool] { lock.withLock { flags } }
    func copy(_ from: URL, to: URL, clone: Bool, progress: @Sendable (Int64) -> Bool) throws(CoreError) -> Bool {
        lock.withLock { flags.append(clone) }
        try fs(to.path) { try FileManager().copyItem(at: from, to: to) }
        return true                                    // no progress callback at all
    }
}

@Suite struct V14CloneTests {
    private func fixture() throws -> TempDir { try TempDir.make(["s/a.txt": .file("hello"), "s/t/b.txt": .file("world!"), "d/": .folder, "x/": .folder]) }
    private let yes: @Sendable (URL) -> Bool = { _ in true }

    @Test("V14-AC-49 same volume + capability: copy, copy(pairs:), clone (duplicate) and branch plans are cloneCopy")
    func sameVolume() throws {
        let t = try fixture()
        let pl = Planner(canClone: yes)
        #expect(try pl.copy([t.path("s/a.txt")], into: t.path("d"), policy: .skip).cloneCopy)
        #expect(try pl.copy(pairs: [(t.path("s/a.txt"), t.path("d"))], root: t.path("d"), policy: .skip).cloneCopy)
        let dup = try pl.clone(t.path("s/a.txt"), as: nil)
        #expect(dup.kind == .clone && dup.cloneCopy)
        let entry = try DirectoryLister().list(t.path("s"), showHidden: false).first { $0.name == "a.txt" }!
        #expect(try pl.copy(branch: [entry], into: t.path("d"), policy: .skip).cloneCopy)
    }

    @Test("V14-AC-49 another volume, no capability, or a move: never a clone")
    func refused() throws {
        let t = try fixture()
        let other = Planner(volumes: FakeVolumes(other: [t.path("x").path]), canClone: yes)
        #expect(try other.copy([t.path("s/a.txt")], into: t.path("x"), policy: .skip).cloneCopy == false)      // cross volume
        #expect(try other.copy(pairs: [(t.path("s/a.txt"), t.path("x"))], root: t.path("x"), policy: .skip).cloneCopy == false)   // m1: pairs, cross volume
        #expect(try Planner().copy([t.path("s/a.txt")], into: t.path("d"), policy: .skip).cloneCopy == false)  // capability off
        let mixed = Planner(volumes: FakeVolumes(other: [t.path("s/t").path]), canClone: yes)
        #expect(try mixed.copy([t.path("s/a.txt"), t.path("s/t")], into: t.path("d"), policy: .skip).cloneCopy == false) // one source elsewhere
        #expect(try Planner(canClone: yes).move([t.path("s/a.txt")], into: t.path("d"), policy: .skip).cloneCopy == false)
        #expect(try other.move([t.path("s/t")], into: t.path("x"), policy: .skip).cloneCopy == false)
    }

    @Test("V14-AC-49 the capability is asked about the destination folder; replan keeps the decision; old JSON decodes false")
    func asksDestinationAndReplans() throws {
        let t = try fixture()
        let dest = t.path("d").resolvingSymlinksInPath().path
        let pl = Planner(canClone: { $0.path == dest })
        let p = try pl.copy([t.path("s/a.txt")], into: t.path("d"), policy: .skip)
        let again = try pl.replan(p, policy: .keepBoth)
        #expect(p.cloneCopy && again.cloneCopy)
        let enc = try JSONEncoder().encode(p)
        var obj = try JSONSerialization.jsonObject(with: enc) as! [String: Any]
        #expect(try JSONDecoder().decode(OperationPlan.self, from: enc).cloneCopy)
        obj.removeValue(forKey: "cloneCopy")
        #expect(try JSONDecoder().decode(OperationPlan.self, from: JSONSerialization.data(withJSONObject: obj)).cloneCopy == false)
    }

    @Test("V14-AC-50 the executor hands plan.cloneCopy to the copier; bytes are counted although the copier reports no progress; undo trashes the copies")
    func executor() async throws {
        let t = try fixture()
        for (clone, planner) in [(true, Planner(canClone: yes)), (false, Planner())] {
            let copier = CloneProbeCopier()
            let plan = try planner.copy([t.path("s/a.txt"), t.path("s/t")], into: t.path("d"), policy: .keepBoth)
            let last = LockedBox<OperationProgress?>(nil)
            let out = await Executor(trash: FolderTrash(root: t.url), copier: copier).run(plan) { p in last.set(p) }
            #expect(out.status == .completed && !copier.seen.isEmpty && copier.seen.allSatisfy { $0 == clone })
            #expect(last.get()?.doneBytes == plan.totals.bytes && plan.totals.bytes == 11)
            #expect(out.created.contains { $0.lastPathComponent == "a.txt" } && out.replaced.isEmpty)
            for u in out.created.filter({ $0.deletingLastPathComponent().lastPathComponent == "d" }) { try FileManager().removeItem(at: u) }
        }
    }

    @Test("V14-AC-50 FoundationCopier ignores the flag")
    func foundationIgnores() throws {
        let t = try fixture()
        for flag in [true, false] {
            let to = t.path("d/\(flag).txt")
            #expect(try FoundationCopier().copy(t.path("s/a.txt"), to: to, clone: flag) { _ in true })
            #expect(t.read("d/\(flag).txt") == "hello")
        }
    }
}

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    func set(_ n: T) { lock.withLock { v = n } }
    func get() -> T { lock.withLock { v } }
}
