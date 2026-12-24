import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct DropRulesTests {
    @Test("M1-AC-25 drop rules: Finder = Copy (Cmd = Move); pane-to-pane = Move on same volume else Copy; Option forces Copy",
          arguments: [
            (DropRules.Source.finder, true, false, false, OperationKind.copy),
            (.finder, false, true, false, .move),
            (.finder, true, true, true, .copy),
            (.otherPane, true, false, false, .move),
            (.otherPane, false, false, false, .copy),
            (.otherPane, true, false, true, .copy),
          ])
    func rules(source: DropRules.Source, same: Bool, cmd: Bool, opt: Bool, expected: OperationKind) {
        #expect(DropRules.operation(from: source, sameVolume: same, command: cmd, option: opt) == expected)
    }

    @Test("M1-AC-26 paste builds Copy/Move plans from pasteboard URLs")
    func paste() throws {
        let t = try TempDir.make(["a": .file("x"), "d/": .folder])
        #expect(try DropRules.plan(.copy, [t.path("a")], into: t.path("d")).kind == .copy)
        #expect(try DropRules.plan(.move, [t.path("a")], into: t.path("d")).kind == .move)
    }
}
