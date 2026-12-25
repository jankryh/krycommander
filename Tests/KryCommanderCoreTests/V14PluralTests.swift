import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14PluralTests {
    @Test("V14-AC-07 Plural.key: Czech 1 / 2-4 / 5+ and 0, English one/other; no inline copy in the app")
    func keys() throws {
        let cs = Locale(identifier: "cs"), en = Locale(identifier: "en")
        #expect([1, 2, 4, 0, 5, 21, 22, 100].map { Plural.key("k", $0, locale: cs) } ==
                ["k.one", "k.few", "k.few", "k.many", "k.many", "k.many", "k.many", "k.many"])
        #expect([1, 2, 0, 5].map { Plural.key("k", $0, locale: en) } == ["k.one", "k.many", "k.many", "k.many"])
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/KryCommander/SyncWindow.swift")
        #expect(!(try String(contentsOf: app, encoding: .utf8)).contains("(2...4)"))
    }
}
