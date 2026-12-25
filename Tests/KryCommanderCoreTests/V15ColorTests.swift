import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15ColorTests {
    @Test("V15-AC-41 #RRGGBB validation: #abc, red, #GGGGGG and a missing # are refused")
    func hex() {
        for ok in ["#FF0000", "#00ff7f", "#123abc"] { #expect(ColorRule.isValidHex(ok), "\(ok)") }
        for bad in ["#abc", "red", "#GGGGGG", "FF0000", "#FF00000", "", "#ff 000"] { #expect(!ColorRule.isValidHex(bad), "\(bad)") }
        #expect(ColorRule(patterns: "*", hex: "#102030").rgb! == (16, 32, 48))
    }

    @Test("V15-AC-41 first match wins; patterns via Glob.anyOf (case-insensitive, ;-lists); files / folders / both")
    func matching() {
        let r = ColorRules([
            ColorRule(patterns: "*.pdf;*.PDF", target: .files, hex: "#FF0000"),
            ColorRule(patterns: "node_modules", target: .folders, hex: "#888888"),
            ColorRule(patterns: "*.pdf", target: .both, hex: "#0000FF"),
            ColorRule(patterns: "*", target: .both, hex: "#00FF00"),
        ])
        #expect(r.match(name: "a.PDF", isDirectory: false)?.hex == "#FF0000")
        #expect(r.match(name: "a.pdf", isDirectory: true)?.hex == "#0000FF", "a folder skips the files-only rule")
        #expect(r.match(name: "node_modules", isDirectory: true)?.hex == "#888888")
        #expect(r.match(name: "node_modules", isDirectory: false)?.hex == "#00FF00", "a file of that name is not a folder rule match")
        #expect(r.match(name: "x.txt", isDirectory: false)?.hex == "#00FF00")
        #expect(ColorRules().match(name: "x", isDirectory: false) == nil)
    }

    @Test("V15-AC-41 50-rule cap, invalid rules dropped on init")
    func cap() {
        let many = (0..<80).map { ColorRule(patterns: "*.a\($0)", hex: "#112233") }
        #expect(ColorRules(many).rules.count == ColorRules.limit && ColorRules(many).rules.last?.patterns == "*.a49")
        let r = ColorRules([ColorRule(patterns: "*.a", hex: "red"), ColorRule(patterns: "", hex: "#112233"), ColorRule(patterns: "*.b", hex: "#112233")])
        #expect(r.rules.map(\.patterns) == ["*.b"])
    }

    @Test("V15-AC-41 workspace: round trip keeps order; a 1.4 file has no rules; an invalid stored rule is dropped, a garbage value does not break the file")
    func persistence() throws {
        var s = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        #expect(s.colorRules.isEmpty)
        s.colorRules = ColorRules([ColorRule(patterns: "*.pdf", target: .files, hex: "#FF0000"), ColorRule(patterns: "node_modules", target: .folders, hex: "#888888")])
        let back = try JSONDecoder().decode(WorkspaceState.self, from: s.encoded())
        #expect(back.colorRules == s.colorRules)

        var obj = try #require(JSONSerialization.jsonObject(with: s.encoded()) as? [String: Any])
        obj["colorRules"] = nil
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).colorRules.isEmpty)
        obj["colorRules"] = [["patterns": "*.a", "target": "both", "hex": "nope"], ["patterns": "*.b", "target": "files", "hex": "#010203"], ["junk": 1], 7]
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).colorRules.rules.map(\.patterns) == ["*.b"])
        obj["colorRules"] = "garbage"
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).colorRules.isEmpty)
    }
}
