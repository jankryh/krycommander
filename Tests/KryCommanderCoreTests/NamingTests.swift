import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct NamingTests {
    @Test("M1-AC-16 validate rejects bad names", arguments: ["", "a/b", "a:b", ".", "..", "nul\u{0}x", String(repeating: "é", count: 128)])
    func invalid(name: String) {
        #expect(throws: CoreError.invalidName(name)) { try Naming.validate(name, existing: []) }
    }

    @Test("M1-AC-16 validate accepts normal names and rejects case-insensitive duplicates")
    func duplicates() throws {
        try Naming.validate("ok.txt", existing: ["other"])
        try Naming.validate(String(repeating: "a", count: 255), existing: [])
        #expect(throws: CoreError.alreadyExists("A.TXT")) { try Naming.validate("A.TXT", existing: ["a.txt"]) }
    }

    @Test("M1-AC-18 clone names", arguments: [
        ("report v1.docx", [], "report v2.docx"), ("x_ver3", [], "x_ver4"),
        ("smlouva verze2.pdf", [], "smlouva verze3.pdf"), ("rev7.md", [], "rev8.md"),
        ("plan-1.txt", [], "plan-2.txt"), ("plan_9", [], "plan_10"),
        ("notes.txt", [], "notes copy.txt"), ("notes.txt", ["notes copy.txt"], "notes copy 2.txt"),
        (".zshrc", [], ".zshrc copy"), ("report v1.docx", ["report v2.docx"], "report v3.docx"),
    ] as [(String, [String], String)])
    func clone(name: String, existing: [String], expected: String) {
        #expect(Naming.cloneName(name, existing: Set(existing)) == expected)
    }

    @Test("M1-AC-12 uniqueName is Finder-style and case-insensitive")
    func unique() {
        #expect(Naming.uniqueName("a.txt", existing: ["b"]) == "a.txt")
        #expect(Naming.uniqueName("a.txt", existing: ["A.TXT"]) == "a 2.txt")
        #expect(Naming.uniqueName("a.txt", existing: ["a.txt", "a 2.txt", "A 3.TXT"]) == "a 4.txt")
        #expect(Naming.uniqueName(".hid", existing: [".hid"]) == ".hid 2")
    }
}

@Suite struct InlineRenameTests {
    @Test("M2-AC-26 base name excludes the extension; dotfiles and multi-dot names")
    func stem() {
        #expect(Naming.stem(of: "report.final.pdf") == "report.final" && Naming.stem(of: ".zshrc") == ".zshrc" && Naming.stem(of: "Makefile") == "Makefile")
        #expect(throws: CoreError.alreadyExists("b")) { try Naming.validate("b", existing: ["b"]) }   // inline error text comes from Core
        #expect(throws: CoreError.invalidName("a/b")) { try Naming.validate("a/b", existing: []) }
    }
}

@Suite struct NamingControlCharTests {
    @Test("validate refuses newline, tab and other control characters", arguments: ["a\nb", "a\tb", "a\u{1}b", "a\u{7F}b", "a\r"])
    func control(name: String) {
        #expect(throws: CoreError.invalidName(name)) { try Naming.validate(name, existing: []) }
    }
}
