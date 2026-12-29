import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V17ArrowTests {
    private let docs = URL(fileURLWithPath: "/Users/x/Docs")
    private func make(_ k: ArrowKind = .copy, count: Int = 3, from: PaneSide? = .left, to: PaneSide = .right, folder: URL? = nil, local: Bool = true) -> TransferArrow? {
        TransferArrow.make(kind: k, count: count, source: from, target: to, targetFolder: folder ?? docs, targetIsLocalFolder: local)
    }
    private func plan(_ kind: OperationKind, to d: URL?, count: Int = 2) -> OperationPlan {
        let mark = FileMark(device: 1, inode: 1, size: 1, modified: Date(timeIntervalSince1970: 0))
        let nodes = (0..<count).map { PlannedNode(source: URL(fileURLWithPath: "/s/\($0)"), destination: (d ?? docs).appendingPathComponent("\($0)"), kind: .file,
                                                 sourceMark: mark, resolution: .create, bytes: 1, items: 1, group: $0) }
        return OperationPlan(kind: kind, policy: .skip, destinationFolder: d, topLevel: nodes, nodes: nodes, strategy: nil)
    }

    @Test("V17-AC-23 make: direction, dash, ask; nil without a pane pair, for the same pane, zero items, or a non-local target")
    func ac23() throws {
        let c = try #require(make(.copy, from: .left, to: .right))
        #expect(c.pointsRight && !c.dashed && c.count == 3 && c.kind == .copy)
        let m = try #require(make(.move, from: .right, to: .left))
        #expect(!m.pointsRight && m.dashed)
        let a = try #require(make(.ask))
        #expect(!a.dashed && a.kind == .ask)
        #expect(make(from: nil) == nil)
        #expect(make(from: .left, to: .left) == nil)
        #expect(make(count: 0) == nil)
        #expect(make(local: false) == nil)
    }

    @Test("V17-AC-23 targetName: root is /, a long name is middle-truncated to 32")
    func targetName() throws {
        #expect(try #require(make(folder: URL(fileURLWithPath: "/"))).targetName == "/")
        #expect(try #require(make()).targetName == "Docs")
        let long = String(repeating: "a", count: 20) + String(repeating: "b", count: 40)
        let n = try #require(make(folder: URL(fileURLWithPath: "/x/\(long)"))).targetName
        #expect(n.count == 32 && n.hasPrefix("aaaa") && n.hasSuffix("bbbb") && n.contains("…"))
        let exact = String(repeating: "c", count: 32)
        #expect(try #require(make(folder: URL(fileURLWithPath: "/x/\(exact)"))).targetName == exact)
    }

    @Test("V17-AC-24 matching: copy or move into the target takes the plan's kind and item count; anything else is nil")
    func ac24() throws {
        let ask = try #require(make(.ask, count: 9))
        let c = try #require(ask.matching(plan(.copy, to: docs, count: 2)))
        #expect(c.kind == .copy && c.count == 2 && c.from == .left && c.targetFolder == docs)
        let m = try #require(ask.matching(plan(.move, to: URL(fileURLWithPath: "/Users/x/Docs/"), count: 4)))
        #expect(m.kind == .move && m.count == 4 && m.dashed)
        #expect(ask.matching(plan(.trash, to: docs)) == nil)
        #expect(ask.matching(plan(.zipInsert, to: docs)) == nil)
        #expect(ask.matching(plan(.copy, to: URL(fileURLWithPath: "/elsewhere"))) == nil)
        #expect(ask.matching(plan(.copy, to: nil)) == nil)
    }

    @Test("V17-AC-25 arrow strings exist in en and cs; source rules of the overlay")
    func ac25() throws {
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for k in ["arrow.copy", "arrow.move", "arrow.ask"] { #expect(en.contains(k) && cs.contains(k), "\(k)") }
        let v = try V15AppSourceTests.text("TransferArrowView.swift")
        #expect(v.split(separator: "\n", omittingEmptySubsequences: false).count <= 300)
        for need in ["hitTest", "return nil", "accessibilityDisplayShouldReduceMotion", "Theme.accent"] { #expect(v.contains(need), "\(need)") }
        for banned in ["/bin/zsh", "sh -c", "Process(", "controlAccentColor", "systemBlue", "registerForDraggedTypes"] { #expect(!v.contains(banned), "\(banned)") }
        #expect(try V15AppSourceTests.text("MainWindowController.swift").contains("takePending()"))
    }
}
