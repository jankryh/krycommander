import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct MultiRenameTests {
    static let utc = TimeZone(identifier: "UTC")!
    static let prague = TimeZone(identifier: "Europe/Prague")!
    // 2023-03-05 23:30:07 UTC
    static let date = Date(timeIntervalSince1970: 1_678_059_007)

    func ctx(_ name: String = "photo", _ ext: String = "jpg", counter: Int = 1, tz: TimeZone = utc) -> RenameContext {
        RenameContext(name: name, ext: ext, parent: "Trip", modified: Self.date, counter: counter, timeZone: tz)
    }
    func item(_ n: String, in dir: String = "/tmp/x", dirKind: Bool = false) -> RenameItem {
        RenameItem(url: URL(fileURLWithPath: "\(dir)/\(n)"), modified: Self.date, isDirectory: dirKind)
    }

    @Test("V13-AC-29 mask parse and render: [N] [E] [P], date parts, literal text, [[; unknown placeholder or unclosed [ -> invalidMask with position")
    func parseRender() throws {
        let m = try RenameMask.parse("[P]_[N]-[Y][M][D]_[h][m][s] [[x]")
        #expect(try m.render(ctx()) == "Trip_photo-20230305_233007 [x]")
        #expect(try RenameMask.parse("[E]").render(ctx()) == "jpg")
        #expect(throws: CoreError.invalidMask("[X] @1")) { try RenameMask.parse("[X]") }
        #expect(throws: CoreError.invalidMask("[n] @3")) { try RenameMask.parse("a_[n]") }     // case-sensitive
        #expect(throws: CoreError.invalidMask("[ @4")) { try RenameMask.parse("abc[N") }
        #expect(throws: CoreError.invalidMask("[N0] @1")) { try RenameMask.parse("[N0]") }
        #expect(throws: CoreError.invalidMask("[N2-x] @1")) { try RenameMask.parse("[N2-x]") }
    }

    @Test("V13-AC-30 [N2-5], [N3], [N2-], out of range, diacritics and emoji count as one character")
    func ranges() throws {
        func r(_ mask: String, _ name: String) throws -> String { try RenameMask.parse(mask).render(ctx(name)) }
        #expect(try r("[N2-5]", "abcdefgh") == "bcde")
        #expect(try r("[N3]", "abcdefgh") == "c")
        #expect(try r("[N2-]", "abcdefgh") == "bcdefgh")
        #expect(try r("[N9]", "abc") == "" && r("[N9-12]", "abc") == "")
        #expect(try r("[N2-99]", "abc") == "bc" && r("[N3-2]", "abcdef") == "")
        #expect(try r("[N2-4]", "žluťoučký") == "luť")
        #expect(try r("[N2]", "a👨‍👩‍👧b") == "👨‍👩‍👧")
        #expect(try r("[N3]", "e\u{301}xy") == "y")      // decomposed é is one character
    }

    @Test("V13-AC-31 counter: start, step, digits; same value in both masks; negative result -> mask error")
    func counter() throws {
        var spec = MultiRenameSpec(); spec.nameMask = "[C]"; spec.extMask = "x[C]"
        spec.counterStart = 1; spec.counterStep = 2; spec.counterDigits = 3
        let names = try (0..<3).map { try MultiRename.newName(item("a.txt"), index: $0, spec: spec) }
        #expect(names == ["001.x001", "003.x003", "005.x005"])
        spec.counterStart = 2; spec.counterStep = -1; spec.counterDigits = 1
        #expect(try MultiRename.newName(item("a.txt"), index: 2, spec: spec) == "0.x0")
        #expect(throws: CoreError.self) { try MultiRename.newName(item("a.txt"), index: 3, spec: spec) }
    }

    @Test("V13-AC-31 extreme counter start/step never crash: newName saturates, sanitized clamps")
    func counterOverflow() throws {
        var spec = MultiRenameSpec(); spec.nameMask = "[N][C]"
        spec.counterStart = .max
        #expect(try MultiRename.newName(item("a.txt"), index: 1, spec: spec) == "a\(Int.max).txt")
        spec.counterStart = 1; spec.counterStep = .max
        #expect(try MultiRename.newName(item("a.txt"), index: 2, spec: spec) == "a\(Int.max).txt")
        spec.counterStep = .min
        #expect(throws: CoreError.self) { try MultiRename.newName(item("a.txt"), index: 2, spec: spec) }
        spec.counterStart = .min; spec.counterStep = .max
        let s = MultiRename.sanitized(spec)
        #expect(s.counterStart == MultiRename.counterRange.lowerBound && s.counterStep == MultiRename.counterRange.upperBound)
        #expect(try MultiRename.newName(item("a.txt"), index: 1, spec: s) == "a0.txt")
    }

    @Test("V13-AC-32 date parts in a given time zone with zero padding; no extension -> empty [E] and no trailing dot")
    func dates() throws {
        var spec = MultiRenameSpec(); spec.nameMask = "[Y]-[M]-[D] [h]:[m]:[s]"; spec.extMask = "[E]"
        #expect(try MultiRename.newName(item("a.txt"), index: 0, spec: spec, timeZone: Self.utc) == "2023-03-05 23:30:07.txt")
        #expect(try MultiRename.newName(item("a.txt"), index: 0, spec: spec, timeZone: Self.prague) == "2023-03-06 00:30:07.txt")
        spec.nameMask = "[N]_[E]"; spec.extMask = "[E]"
        #expect(try MultiRename.newName(item("Makefile"), index: 0, spec: spec) == "Makefile_")
        spec.nameMask = "[N]"
        #expect(try MultiRename.newName(item("Makefile"), index: 0, spec: spec) == "Makefile")
        #expect(try MultiRename.newName(item(".zshrc"), index: 0, spec: spec) == ".zshrc")
        #expect(try MultiRename.newName(item("my.dir", dirKind: true), index: 0, spec: spec) == "my.dir")
    }

    @Test("V13-AC-33 search & replace literal/regex, case toggle, first/all, $1 groups, invalid regex, case conversion last")
    func searchReplace() throws {
        var s = MultiRenameSpec(); s.search = "a"; s.replace = "_"
        #expect(try MultiRename.newName(item("Banana.txt"), index: 0, spec: s) == "B_n_n_.txt")
        s.caseSensitive = true
        #expect(try MultiRename.newName(item("Banana.txt"), index: 0, spec: s) == "B_n_n_.txt")
        s.search = "A"
        #expect(try MultiRename.newName(item("Banana.txt"), index: 0, spec: s) == "Banana.txt")
        s.caseSensitive = false; s.replaceAll = false
        #expect(try MultiRename.newName(item("Banana.txt"), index: 0, spec: s) == "B_nana.txt")
        s.regex = true; s.search = "(\\d+)-(\\w+)"; s.replace = "$2_$1"; s.replaceAll = true
        #expect(try MultiRename.newName(item("12-ab 34-cd.txt"), index: 0, spec: s) == "ab_12 cd_34.txt")
        s.replaceAll = false
        #expect(try MultiRename.newName(item("12-ab 34-cd.txt"), index: 0, spec: s) == "ab_12 34-cd.txt")
        s.search = "(unclosed"
        #expect(throws: CoreError.invalidMask("regex: (unclosed")) { try MultiRename.newName(item("a"), index: 0, spec: s) }
        var c = MultiRenameSpec(); c.search = "foo"; c.replace = "BAR"; c.caseMode = .lower
        #expect(try MultiRename.newName(item("Foo.TXT"), index: 0, spec: c) == "bar.txt")   // lower applies after replace
        c.caseMode = .upper; #expect(try MultiRename.newName(item("Foo.txt"), index: 0, spec: c) == "BAR.TXT")
        c.search = ""; c.caseMode = .firstUpper; #expect(try MultiRename.newName(item("élan vital.txt"), index: 0, spec: c) == "Élan vital.txt")
    }

    @Test("V13-AC-33 a typed regex is bounded: catastrophic backtracking and over-long patterns are refused, not run")
    func regexBounded() throws {
        var s = MultiRenameSpec(); s.regex = true; s.search = "(a+)+$"; s.replace = "x"
        let evil = String(repeating: "a", count: 40) + "b"
        #expect(throws: CoreError.invalidMask("regex: too complex")) { try MultiRename.newName(item(evil), index: 0, spec: s) }
        s.search = String(repeating: "a", count: MultiRename.maxPatternLength + 1)
        #expect(throws: CoreError.invalidMask("regex: too long")) { try MultiRename.newName(item("a"), index: 0, spec: s) }
        s.search = "a"      // a normal pattern on a long name still works
        #expect(try MultiRename.newName(item(String(repeating: "a", count: 200)), index: 0, spec: s).count == 200)
    }

    @Test("regex replace on a ZWJ emoji name does not crash and is deterministic")
    func regexGrapheme() throws {
        var s = MultiRenameSpec(); s.regex = true; s.search = "."; s.replace = "_"
        let n = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}x"   // ICU matches code points: 3 emoji + 2 ZWJ + x
        #expect(try MultiRename.newName(item(n), index: 0, spec: s) == "______")
        s.search = "(.)"; s.replace = "$1"
        #expect(try MultiRename.newName(item(n), index: 0, spec: s) == n)
        s.search = "."; s.replace = "_"; s.replaceAll = false
        #expect(try MultiRename.newName(item(n), index: 0, spec: s) == "_" + String(n.unicodeScalars.dropFirst()))
    }

    @Test("regex template matches Foundation: \\x escape, multi-digit $NN, out-of-range $N empty, trailing backslash dropped, $01 = group 0 + 1")
    func regexTemplate() throws {
        var s = MultiRenameSpec(); s.regex = true; s.search = "(a)(b)"
        func r(_ t: String) throws -> String { s.replace = t; return try MultiRename.newName(item("ab"), index: 0, spec: s) }
        #expect(try r("\\$1") == "$1")           // \x escape
        #expect(try r("\\n") == "n")
        #expect(try r("$2$1") == "ba")
        #expect(try r("$3") == "")                // out of range
        #expect(try r("x\\") == "x")              // trailing backslash
        #expect(try r("$01") == "ab1")            // group 0, then "1"
        s.search = "(a)(b)()()()()()()()()()"     // 11 groups
        #expect(try r("$10") == "")               // group 10 exists (empty)
        #expect(try r("$11") == "")               // group 11 exists, not group 1 + "1"
        s.search = "(a)(b)"
        #expect(try r("$10") == "a0")             // only 2 groups: $1 then "0"
    }

    @Test("rename duplicate check folds case and NFC but not diacritics")
    func renameFold() throws {
        var s = MultiRenameSpec(); s.extMask = ""
        func status(_ mask: String, existing: String) throws -> RenameStatus {
            s.nameMask = mask
            return try MultiRename.preview(items: [item("x")], spec: s, existing: ["x", existing])[0].status
        }
        #expect(try status("e", existing: "E") == .exists)                    // case
        #expect(try status("e", existing: "\u{E9}") == .ok)                   // e vs é are different names
        #expect(try status("\u{E9}", existing: "e\u{301}") == .exists)        // NFC == NFD
    }

    @Test("batchRename uses the same fold as the preview: é beside e is fine, NFC vs NFD and Foo vs foo are refused")
    func batchRenameFold() throws {
        let t = try TempDir.make(["x.txt": .file("X"), "e.txt": .file("E"), "e\u{301}.dat": .file("D"), "foo": .file("F")])
        _ = try Planner().batchRename([(t.path("x.txt"), "\u{E9}.txt")])
        #expect(throws: CoreError.alreadyExists("\u{E9}.dat")) { try Planner().batchRename([(t.path("x.txt"), "\u{E9}.dat")]) }
        #expect(throws: CoreError.alreadyExists("Foo")) { try Planner().batchRename([(t.path("x.txt"), "Foo")]) }
        var s = MultiRenameSpec(); s.extMask = "dat"; s.nameMask = "\u{E9}"
        let row = try MultiRename.preview(items: [RenameItem(url: t.path("x.txt"), modified: Date())], spec: s, existing: ["x.txt", "e\u{301}.dat"])[0]
        #expect(row.status == .exists)
    }

    @Test("V13-AC-34 preview flags invalid, duplicate (case-insensitive, also against unchanged batch items) and exists; unchanged stay out; canStart")
    func preview() throws {
        var s = MultiRenameSpec(); s.nameMask = "[N2-]"; s.extMask = "[E]"
        let items = [item("xa.txt"), item("xb.txt"), item("B.txt"), item("c.txt")]
        let rows = try MultiRename.preview(items: items, spec: s, existing: ["xa.txt", "xb.txt", "B.txt", "c.txt", "a.txt", "other"])
        // xa -> a.txt (exists untouched), xb -> b.txt (clashes with B.txt = unchanged? B.txt -> .txt invalid), c.txt -> .txt
        #expect(rows.map(\.newName) == ["a.txt", "b.txt", ".txt", ".txt"])
        #expect(rows[0].status == .exists && rows[1].status == .ok)
        #expect(rows[2].status == .invalid || rows[2].status == .duplicate)
        #expect(!MultiRename.canStart(rows))

        s.nameMask = "[N]"
        let same = try MultiRename.preview(items: items, spec: s, existing: ["xa.txt", "xb.txt", "B.txt", "c.txt"])
        #expect(same.allSatisfy { $0.status == .unchanged } && !MultiRename.canStart(same) && MultiRename.pairs(same).isEmpty)

        s.nameMask = "same"
        let dup = try MultiRename.preview(items: [item("p.txt"), item("q.txt")], spec: s, existing: ["p.txt", "q.txt"])
        #expect(dup.map(\.status) == [.duplicate, .duplicate])
        s.nameMask = "[N]"; s.search = "p"; s.replace = "Q"
        let cs = try MultiRename.preview(items: [item("p.txt"), item("q.txt")], spec: s, existing: ["p.txt", "q.txt"])
        #expect(cs[0].status == .duplicate)                                     // Q.txt vs the unchanged q.txt
        for bad in ["..", "a/b", "a:b", ""] {
            var b = MultiRenameSpec(); b.nameMask = bad; b.extMask = ""
            let r = try MultiRename.preview(items: [item("zz.txt")], spec: b, existing: ["zz.txt"])
            #expect(r[0].status == .invalid, "\(bad)")
        }
        var long = MultiRenameSpec(); long.nameMask = String(repeating: "é", count: 130); long.extMask = ""
        #expect(try MultiRename.preview(items: [item("zz.txt")], spec: long, existing: ["zz.txt"])[0].status == .invalid)   // 260 UTF-8 bytes
        var ok = MultiRenameSpec(); ok.nameMask = "new[C]"; ok.extMask = "[E]"
        let good = try MultiRename.preview(items: [item("a.txt"), item("b.txt")], spec: ok, existing: ["a.txt", "b.txt", "keep"])
        #expect(good.map(\.newName) == ["new1.txt", "new2.txt"] && MultiRename.canStart(good))
    }

    @Test("V13-AC-35 batchRename: one plan with one node per item; swap a<->b and cycle a->b->c->a run via temp names; undo restores all")
    func swapCycleUndo() async throws {
        let t = try TempDir.make(["a": .file("A"), "b": .file("B"), "c": .file("C"), "keep": .file("K")])
        let journal = try Journal(directory: t.path("journal"))
        for pairs in [[("a", "b"), ("b", "a")], [("a", "b"), ("b", "c"), ("c", "a")]] {
            let plan = try Planner().batchRename(pairs.map { (t.path($0.0), $0.1) })
            #expect(plan.kind == .batchRename && plan.topLevel.count == pairs.count && plan.topLevel.allSatisfy { $0.sourceMark != .none })
            let before = ["a": t.read("a")!, "b": t.read("b")!, "c": t.read("c")!]
            let out = await Executor(trash: FolderTrash(root: t.url), journal: journal).run(plan) { _ in }
            #expect(out.status == .completed)
            for (f, to) in pairs { #expect(t.read(to) == before[f]) }
            #expect(t.names().filter { $0.hasPrefix(".krycommander") }.isEmpty)
            let rec = try #require(await journal.records().last)
            let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
            #expect(await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(undo).completed)
            for (k, v) in before { #expect(t.read(k) == v) }
            #expect(t.names().filter { $0.hasPrefix(".krycommander") }.isEmpty)
        }
    }

    @Test("V13-AC-35 batchRename refuses duplicates, a clash with an untouched item, invalid names and a changed file; a failure rolls back")
    func refusals() async throws {
        let t = try TempDir.make(["a": .file("A"), "b": .file("B"), "keep": .file("K")])
        #expect(throws: CoreError.alreadyExists("X")) { try Planner().batchRename([(t.path("a"), "x"), (t.path("b"), "X")]) }
        #expect(throws: CoreError.alreadyExists("keep")) { try Planner().batchRename([(t.path("a"), "keep")]) }
        #expect(throws: CoreError.invalidName("a/b")) { try Planner().batchRename([(t.path("a"), "a/b")]) }
        #expect(throws: CoreError.noOp) { try Planner().batchRename([]) }
        let plan = try Planner().batchRename([(t.path("a"), "a2"), (t.path("b"), "b2")])
        try "changed".write(to: t.path("b"), atomically: true, encoding: .utf8)
        let out = await Executor(trash: FolderTrash(root: t.url)).run(plan) { _ in }
        #expect(out.status == .failed && out.error == .changedSinceReview(t.path("b").path) && t.exists("a") && !t.exists("a2"))
        // Rollback: the second move fails (target appears after planning), the first is moved back.
        let t2 = try TempDir.make(["a": .file("A"), "b": .file("B")])
        let p2 = try Planner().batchRename([(t2.path("a"), "a2"), (t2.path("b"), "b2")])
        try "late".write(to: t2.path("b2"), atomically: true, encoding: .utf8)
        let o2 = await Executor(trash: FolderTrash(root: t2.url)).run(p2) { _ in }
        #expect(o2.status == .failed && t2.exists("a") && !t2.exists("a2") && t2.exists("b"))
    }

    @Test("V13-AC-36 case-only change A.TXT -> a.txt succeeds, also in a batch with other renames, and undoes")
    func caseOnly() async throws {
        let t = try TempDir.make(["A.TXT": .file("A"), "b.txt": .file("B")])
        let journal = try Journal(directory: t.path("journal"))
        let plan = try Planner().batchRename([(t.path("A.TXT"), "a.txt"), (t.path("b.txt"), "B.txt")])
        let o = await Executor(trash: FolderTrash(root: t.url), journal: journal).run(plan) { _ in }
        #expect(o.status == .completed, "\(o) \(t.names())")
        #expect(Set(t.names().filter { $0 != "journal" && $0 != ".Trash" }) == ["a.txt", "B.txt"] && t.read("a.txt") == "A" && t.read("B.txt") == "B")
        let rec = try #require(await journal.records().last)
        let undo = try UndoPlanner().plan(undo: rec, all: await journal.records())
        #expect(await UndoExecutor(trash: FolderTrash(root: t.url), journal: journal).run(undo).completed)
        #expect(Set(t.names().filter { $0 != "journal" && $0 != ".Trash" }) == ["A.TXT", "b.txt"])
    }

    @Test("V13-AC-37 multiRename settings round-trip in WorkspaceState; a 1.2 file decodes with defaults")
    func persistence() throws {
        let home = URL(fileURLWithPath: "/Users/jan")
        var s = WorkspaceState(home: home)
        s.multiRename.nameMask = "img_[C]"; s.multiRename.extMask = "[E]"; s.multiRename.search = "a(b)"; s.multiRename.replace = "$1"
        s.multiRename.regex = true; s.multiRename.caseSensitive = true; s.multiRename.replaceAll = false
        s.multiRename.caseMode = .upper; s.multiRename.counterStart = 5; s.multiRename.counterStep = 3; s.multiRename.counterDigits = 4
        let back = try JSONDecoder().decode(WorkspaceState.self, from: s.encoded())
        #expect(back.multiRename == s.multiRename)
        var json = try JSONSerialization.jsonObject(with: WorkspaceState(home: home).encoded()) as! [String: Any]
        json["multiRename"] = nil
        let old = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: json))
        let d = old.multiRename
        #expect(d.nameMask == "[N]" && d.extMask == "[E]" && d.counterStart == 1 && d.counterStep == 1 && d.counterDigits == 1 && d.search.isEmpty)
    }

    @Test("Counter start/step at Int.max / Int.min is clamped and never traps; names are deterministic")
    func counterExtremes() {
        let it = item("a.txt")
        func spec(_ start: Int, _ step: Int) -> MultiRenameSpec {
            var s = MultiRenameSpec(); s.nameMask = "[C]"; s.extMask = ""; s.counterStart = start; s.counterStep = step; s.counterDigits = 1
            return s
        }
        #expect((try? MultiRename.newName(it, index: 0, spec: MultiRename.sanitized(spec(.max, 1)))) == "999999999")
        #expect((try? MultiRename.newName(it, index: 1, spec: MultiRename.sanitized(spec(1, .max)))) == "1000000000")
        #expect((try? MultiRename.newName(it, index: 2, spec: MultiRename.sanitized(spec(.max, .max)))) == "2999999997")
        for (start, step) in [(Int.min, Int.min), (Int.min, Int.max), (Int.max, Int.min), (5, Int.min)] {
            let clean = MultiRename.sanitized(spec(start, step))
            #expect(MultiRename.counterRange.contains(clean.counterStart) && MultiRename.counterRange.contains(clean.counterStep))
            for i in 0..<3 { _ = try? MultiRename.newName(it, index: i, spec: clean) }   // negative counter throws, must not trap
            for i in 0..<3 { _ = try? MultiRename.newName(it, index: i, spec: spec(start, step)) }   // unsanitized: saturates
        }
        #expect(MultiRename.counter(start: .max, step: .max, index: 2) == .max)
        #expect(MultiRename.counter(start: .min, step: .max, index: 2) == .max)
        #expect(MultiRename.counter(start: 3, step: 2, index: 4) == 11)
    }
}
