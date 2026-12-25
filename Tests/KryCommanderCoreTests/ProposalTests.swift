import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct ProposalTests {
    /// root/{docs/{a.txt,b.txt,c.txt}, inbox/, Photo.JPG, sub/deep.txt}, outside/o.txt. All visible to the model via ids.
    struct W {
        let t: TempDir, root: URL, tb: AIToolbox
        var files: FileIDTable { tb.files }
        func id(_ rel: String) -> String { files.register(root.appendingPathComponent(rel), mark: try! FileMark.of(root.appendingPathComponent(rel)),
                                                          isDirectory: (try? FileInfo.read(root.appendingPathComponent(rel)))?.kind == .directory) }
        var validator: ProposalValidator { ProposalValidator(roots: tb.roots) }
        func check(_ ops: [[String: Any]]) -> Result<Proposal, ProposalProblems> {
            validator.validate(AIFix.json(["operations": ops]), files: files)
        }
        func problems(_ ops: [[String: Any]]) -> [ProposalProblemCode] {
            if case .failure(let p) = check(ops) { return p.list.map(\.code) }; return []
        }
    }
    static func world() throws -> W {
        let t = try TempDir.make(["root/docs/a.txt": .file("A"), "root/docs/b.txt": .file("B"), "root/docs/c.txt": .file("C"),
                                  "root/inbox/x": .file("x"), "root/Photo.JPG": .file("p"), "root/sub/deep.txt": .file("d"),
                                  "outside/o.txt": .file("o")])
        let root = t.path("root").resolvingSymlinksInPath()
        return W(t: t, root: root, tb: AIToolbox(isPlaceholder: { _ in false }, roots: [root]))
    }

    @Test("M4-AC-06 a valid proposal of all four ops passes and keeps order; refs resolve")
    func valid() throws {
        let w = try Self.world()
        let r = w.check([["op": "new_folder", "ref": "arch", "parent": w.id("docs"), "name": "Archive"],
                         ["op": "move", "source": w.id("docs/a.txt"), "to": "arch"],
                         ["op": "rename", "source": w.id("docs/b.txt"), "name": "beta.txt"],
                         ["op": "trash", "source": w.id("docs/c.txt")]])
        guard case .success(let p) = r else { Issue.record("\(r)"); return }
        #expect(p.steps.map(\.kind) == [.newFolder, .move, .rename, .trash] && p.refPaths["arch"]?.lastPathComponent == "Archive")
    }

    @Test("M4-AC-06 at most 500 operations: 500 pass, 501 are refused as a whole")
    func limit() throws {
        let w = try Self.world()
        let ops: (Int) -> [[String: Any]] = { n in (0..<n).map { ["op": "new_folder", "ref": "f\($0)", "parent": w.id("inbox"), "name": "n\($0)"] } }
        if case .failure(let p) = w.check(ops(500)) { Issue.record("500 refused: \(p)") }
        guard case .failure(let p) = w.check(ops(501)) else { Issue.record("501 accepted"); return }
        #expect(p.list.map(\.code) == [.tooManyOperations])
        #expect(w.problems([]) == [.malformed])
    }

    @Test("M4-AC-06 sources must be run-scoped ids: unknown, foreign-run, raw paths and changed files are rejected")
    func ids() throws {
        let w = try Self.world()
        let other = AIToolbox(isPlaceholder: { _ in false }, roots: [w.root])
        let foreign = other.files.register(w.root.appendingPathComponent("docs/a.txt"), mark: try FileMark.of(w.root.appendingPathComponent("docs/a.txt")), isDirectory: false)
        #expect(w.problems([["op": "trash", "source": "zzzz-9"]]) == [.unknownID])
        #expect(w.problems([["op": "trash", "source": foreign]]) == [.unknownID])
        #expect(w.problems([["op": "trash", "source": w.root.appendingPathComponent("docs/a.txt").path]]) == [.unknownID])
        let id = w.id("docs/a.txt")
        try "changed content!".write(to: w.root.appendingPathComponent("docs/a.txt"), atomically: false, encoding: .utf8)
        #expect(w.problems([["op": "trash", "source": id]]) == [.changed])
        let gone = w.id("docs/b.txt"); try FileManager.default.removeItem(at: w.root.appendingPathComponent("docs/b.txt"))
        #expect(w.problems([["op": "rename", "source": gone, "name": "q"]]) == [.changed])
    }

    @Test("M4-AC-06 a destination folder replaced at the same path is .changed (device + inode)")
    func replacedFolder() throws {
        let w = try Self.world()
        let dst = w.id("inbox"), src = w.id("docs/a.txt")
        let fm = FileManager.default
        try fm.moveItem(at: w.root.appendingPathComponent("inbox"), to: w.root.appendingPathComponent("inbox-old"))
        try fm.createDirectory(at: w.root.appendingPathComponent("inbox"), withIntermediateDirectories: false)
        #expect(w.problems([["op": "move", "source": src, "to": dst]]) == [.changed])
    }

    @Test("M4-AC-06 destinations must stay inside approved roots; links out, the root itself and credential names are refused")
    func roots() throws {
        let w = try Self.world()
        let outDir = w.tb.files.register(w.t.path("outside"), mark: try FileMark.of(w.t.path("outside")), isDirectory: true)
        let outFile = w.tb.files.register(w.t.path("outside/o.txt"), mark: try FileMark.of(w.t.path("outside/o.txt")), isDirectory: false)
        #expect(w.problems([["op": "move", "source": w.id("docs/a.txt"), "to": outDir]]) == [.outside])
        #expect(w.problems([["op": "trash", "source": outFile]]) == [.outside])
        try FileManager.default.createSymbolicLink(atPath: w.root.appendingPathComponent("escape").path, withDestinationPath: w.t.path("outside").path)
        let esc = w.files.register(w.root.appendingPathComponent("escape"), mark: .none, isDirectory: true)
        #expect(w.problems([["op": "move", "source": w.id("docs/a.txt"), "to": esc]]) == [.outside])
        #expect(w.problems([["op": "trash", "source": esc]]).count == 1)
        #expect(w.problems([["op": "rename", "source": w.id("docs/a.txt"), "name": ".env"]]) == [.outside])      // credential names are not creatable
        #expect(w.problems([["op": "rename", "source": w.id("docs/a.txt"), "name": "id_rsa"]]) == [.outside])
        #expect(w.problems([["op": "trash", "source": w.files.register(w.root, mark: try FileMark.of(w.root), isDirectory: true)]]) == [.outside])
    }

    @Test("M4-AC-06 names: M1-AC-16 rules, no existing target, no case-insensitive collisions, no no-op")
    func names() throws {
        let w = try Self.world()
        let a = w.id("docs/a.txt"), b = w.id("docs/b.txt"), c = w.id("docs/c.txt")
        for bad in ["", " x", "x ", "..", ".", "a/b", "a:b", "nul\0x", String(repeating: "x", count: 256)] {
            #expect(w.problems([["op": "rename", "source": a, "name": bad]]).first.map { [.invalidName, .missingField].contains($0) } == true, "\(bad)")
        }
        #expect(w.problems([["op": "rename", "source": a, "name": "B.TXT"]]) == [.exists])                  // b.txt exists, case-insensitive
        #expect(w.problems([["op": "rename", "source": a, "name": "a.txt"]]) == [.noChange])
        #expect(w.problems([["op": "rename", "source": a, "name": "n.txt"], ["op": "rename", "source": b, "name": "N.TXT"]]) == [.collision])
        #expect(w.problems([["op": "move", "source": a, "to": w.id("inbox")], ["op": "move", "source": w.id("sub/deep.txt"), "to": w.id("inbox")]]) == [])
        #expect(w.problems([["op": "new_folder", "ref": "p", "parent": w.id("docs"), "name": "A.txt"]]) == [.exists])
        #expect(w.problems([["op": "new_folder", "ref": "p", "parent": w.id("docs"), "name": "Z"], ["op": "new_folder", "ref": "q", "parent": w.id("docs"), "name": "z"]]) == [.collision])
        #expect(w.problems([["op": "move", "source": a, "to": w.id("docs")]]) == [.noChange])
        _ = c
        // two moves of equal file names into one folder collide
        try "x".write(to: w.root.appendingPathComponent("sub/a.txt"), atomically: false, encoding: .utf8)
        #expect(w.problems([["op": "move", "source": a, "to": w.id("inbox")], ["op": "move", "source": w.id("sub/a.txt"), "to": w.id("inbox")]]) == [.collision])
    }

    @Test("M4-AC-06 no folder into itself, no item twice, refs defined before use, duplicate refs, nested items")
    func structure() throws {
        let w = try Self.world()
        try FileManager.default.createDirectory(at: w.root.appendingPathComponent("sub/inner"), withIntermediateDirectories: false)
        let docs = w.id("docs"), a = w.id("docs/a.txt"), sub = w.id("sub")
        #expect(w.problems([["op": "move", "source": docs, "to": docs]]) == [.intoItself])
        #expect(w.problems([["op": "move", "source": w.id("sub"), "to": w.id("sub")]]) == [.intoItself])
        #expect(w.problems([["op": "move", "source": sub, "to": w.id("sub/inner")]]) == [.intoItself])
        #expect(w.problems([["op": "rename", "source": a, "name": "x1"], ["op": "trash", "source": a]]) == [.usedTwice])
        #expect(w.problems([["op": "move", "source": a, "to": "later"], ["op": "new_folder", "ref": "later", "parent": docs, "name": "L"]]) == [.undefinedRef])
        #expect(w.problems([["op": "new_folder", "ref": "r", "parent": docs, "name": "L1"], ["op": "new_folder", "ref": "r", "parent": docs, "name": "L2"]]) == [.duplicateRef])
        #expect(w.problems([["op": "rename", "source": docs, "name": "documents"], ["op": "trash", "source": a]]) == [.nested])
        #expect(w.problems([["op": "move", "source": a, "to": w.id("Photo.JPG")]]) == [.notFolder])
    }

    @Test("M4-AC-06 hostile JSON: unknown fields/ops, wrong types, deep nesting, garbage and oversize are rejected whole")
    func hostile() throws {
        let w = try Self.world()
        let a = w.id("docs/a.txt")
        let raw: [(String, String)] = [
            ("not json", "{{{"), ("array top", "[1]"), ("no ops", "{}"), ("ops not array", #"{"operations":"x"}"#),
            ("extra top field", #"{"operations":[{"op":"trash","source":"\#(a)"}],"run":"rm -rf /"}"#),
            ("extra op field", #"{"operations":[{"op":"trash","source":"\#(a)","force":true}]}"#),
            ("unknown op", #"{"operations":[{"op":"delete","source":"\#(a)"}]}"#), ("copy op", #"{"operations":[{"op":"copy","source":"\#(a)","to":"x"}]}"#),
            ("op not string", #"{"operations":[{"op":5}]}"#), ("op is a string", #"{"operations":["trash"]}"#),
            ("source is number", #"{"operations":[{"op":"trash","source":7}]}"#), ("null source", #"{"operations":[{"op":"trash","source":null}]}"#),
            ("deep", String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000)),
            ("deep obj", #"{"operations":[{"op":"trash","source":""# + a + #"","x":"# + String(repeating: #"{"a":"#, count: 100) + "1" + String(repeating: "}", count: 100) + "}]}"),
        ]
        for (name, s) in raw {
            guard case .failure(let p) = w.validator.validate(Data(s.utf8), files: w.files) else { Issue.record("\(name) accepted"); continue }
            #expect(!p.list.isEmpty, "\(name)")
        }
        let big = Data(("{\"operations\":[],\"pad\":\"" + String(repeating: "x", count: ProposalValidator.maxBytes) + "\"}").utf8)
        if case .success = w.validator.validate(big, files: w.files) { Issue.record("oversize accepted") }
        #expect(w.tb.roots.roots.count == 1)
    }

    @Test("M4-AC-06 up to 20 problems are reported together")
    func twenty() throws {
        let w = try Self.world()
        let ops = (0..<40).map { i in ["op": "trash", "source": "zzzz-\(i + 1)"] }
        guard case .failure(let p) = w.check(ops) else { Issue.record("accepted"); return }
        #expect(p.list.count == 20 && p.more)
        guard case .failure(let p3) = w.check([["op": "trash", "source": "q-1"], ["op": "move", "source": "q-2", "to": "q-3"], ["op": "bogus"]]) else { return }
        #expect(p3.list.count >= 3 && !p3.more)
    }

    // MARK: review

    @Test("M4-AC-07 trash starts unchecked, others checked; unchecking a new_folder disables dependent rows; selectedSteps resolves refs")
    func review() throws {
        let w = try Self.world()
        guard case .success(let p) = w.check([
            ["op": "new_folder", "ref": "arch", "parent": w.id("docs"), "name": "Archive"],
            ["op": "new_folder", "ref": "deep", "parent": "arch", "name": "Deep"],
            ["op": "move", "source": w.id("docs/a.txt"), "to": "arch"],
            ["op": "move", "source": w.id("docs/b.txt"), "to": "deep"],
            ["op": "rename", "source": w.id("docs/c.txt"), "name": "see.txt"],
            ["op": "trash", "source": w.id("Photo.JPG")]]) else { Issue.record("invalid"); return }
        var rv = ProposalReview(p)
        #expect(rv.rows.map(\.checked) == [true, true, true, true, true, false])
        #expect(rv.rows(in: .trash).count == 1 && rv.rows(in: .newFolders).count == 2 && rv.rows(in: .moves).count == 2 && rv.rows(in: .renames).count == 1)
        #expect(rv.selectedSteps().map(\.kind) == [.newFolder, .newFolder, .move, .move, .rename])
        let moveA = rv.selectedSteps()[2]
        #expect(moveA.folder == .existing(w.root.appendingPathComponent("docs/Archive")))      // ref resolved
        rv.toggle(1)                                    // uncheck "Deep"
        #expect(rv.rows.map(\.enabled) == [true, true, true, false, true, true])
        #expect(rv.selectedSteps().map(\.id) == [0, 2, 4])
        rv.toggle(3); #expect(rv.rows[3].checked)       // disabled rows ignore toggles
        rv.toggle(0)                                    // uncheck "Archive": everything below goes
        #expect(rv.rows.map(\.enabled) == [true, false, false, false, true, true] && rv.selectedSteps().map(\.id) == [4])
        rv.toggle(0); rv.toggle(1)
        #expect(rv.selectedSteps().map(\.id) == [0, 1, 2, 3, 4])
        rv.toggle(5); #expect(rv.selectedSteps().last?.kind == .trash)
    }
}
