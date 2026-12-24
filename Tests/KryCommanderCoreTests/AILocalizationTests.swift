import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct AILocalizationTests {
    @Test("M4 strings: AI error/problem keys and every L(\"…\") literal used by the app exist in en and cs")
    func keys() throws {
        let en = Set(try LocalizationTests.keys("en")), cs = Set(try LocalizationTests.keys("cs"))
        #expect(en == cs)
        for k in AIError.allLocalizationKeys { #expect(en.contains(k), "missing \(k)") }
        for c in ProposalProblemCode.allCases { #expect(en.contains("ai.problem.\(c.rawValue)"), "missing problem \(c)") }
        #expect(CommandRegistry.byID("ask") != nil && en.contains("cmd.ask") && en.contains("cmd.aiProposal"))
        // every literal key passed to L("…") in the app sources
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/KryCommander")
        let re = try NSRegularExpression(pattern: #"\bL\("([A-Za-z0-9_.]+)""#)
        var used = Set<String>()
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path) where f.hasSuffix(".swift") {
            let t = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
            for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)) { used.insert(String(t[Range(m.range(at: 1), in: t)!])) }
        }
        let dynamic: Set<String> = ["ai.cap."]     // built as "ai.cap.\(reason)"
        _ = dynamic
        for r in ["calls", "time", "context"] { #expect(en.contains("ai.cap.\(r)")) }
        let missing = used.filter { !$0.hasSuffix(".") && !en.contains($0) }.sorted()   // "col." etc. are dynamic prefixes
        #expect(missing.isEmpty, "missing in en/cs: \(missing)")
        #expect(used.count > 100)
    }
}
