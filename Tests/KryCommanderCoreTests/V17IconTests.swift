import Testing
import Foundation

/// V17-AC-20: the 16/32 px sources carry a bolder arrow and no bottom bars. The large drawings are checked by the review command in the plan.
@Suite struct V17IconTests {
    @Test("V17-AC-20 GSl.svg and GSd.svg: no dashed outline, no bottom bars, arrow stroke 104")
    func smallIcons() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/icon-src")
        for f in ["GSl.svg", "GSd.svg"] {
            let t = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
            #expect(!t.contains("stroke-dasharray") && !t.contains("y=\"700\""), "\(f)")
            #expect(t.contains("stroke-width=\"104\"") && t.contains("M618 540 L760 625 L618 710 Z"), "\(f)")
        }
    }
}
