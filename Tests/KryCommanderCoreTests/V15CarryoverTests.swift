import Testing
import Foundation
@testable import KryCommanderCore

/// Boundary tests for gaps found in the 1.4 QA, closed before the 1.5 work.
@Suite struct V15CarryoverTests {
    @Test("OutputBuffer: exactly at the cap is kept whole and not truncated; one more byte is dropped and flagged")
    func outputBufferCap() {
        let at = OutputBuffer(limit: 10); at.append(Data(repeating: 0x61, count: 10))
        #expect(!at.isTruncated && at.text() == String(repeating: "a", count: 10))
        at.append(Data("b".utf8))
        #expect(at.isTruncated && at.text(notice: "") == String(repeating: "a", count: 10))
        let split = OutputBuffer(limit: 10); split.append(Data(repeating: 0x61, count: 6)); split.append(Data(repeating: 0x62, count: 4))
        #expect(!split.isTruncated && split.text() == "aaaaaabbbb")
    }

    @Test("ShortcutMap.validate: Ctrl alone is a modifier; plain, Shift and Option alone need one")
    func ctrlOnly() {
        let m = ShortcutMap()
        #expect(m.validate(KeyChord(modifiers: [.control], key: "J"), for: "x") == .ok)
        for mods: KeyChord.Modifiers in [[], [.shift], [.option], [.shift, .option]] {
            #expect(m.validate(KeyChord(modifiers: mods, key: "J"), for: "x") == .needsModifier)
        }
    }

    @Test("ContentSearch: a file of exactly maxFileSize is searched, one byte more is skipped")
    func maxFileSizeBoundary() throws {
        let t = try TempDir.make(["eq.txt": .file("needle" + String(repeating: " ", count: 14)), "over.txt": .file("needle" + String(repeating: " ", count: 15))])
        var spec = ContentSearchSpec(text: "needle"); spec.maxFileSize = 20
        var events: [ContentEvent] = []
        _ = try ContentSearch.walk(root: t.url, spec: spec, isPlaceholder: { _ in false }, shouldStop: { false }, emit: { events.append($0) })
        #expect(ContentSearchTests.hits(events).map { $0.url.lastPathComponent } == ["eq.txt"])
        #expect(ContentSearchTests.skips(events) == ["over.txt": .tooLarge])
    }

    @Test("FileCompare: a too large RIGHT file alone is tooLarge; exactly maxBytes is compared")
    func rightOnlyTooLarge() async throws {
        var limits = CompareLimits(); limits.maxBytes = 10
        let t = try TempDir.make(["a": .file("x"), "b": .file("12345678901"), "c": .file("1234567890")])
        let over = try await FileCompare.prepare(left: t.path("a"), right: t.path("b"), limits: limits, isPlaceholder: { _ in false })
        #expect(over == .tooLarge)
        let at = try await FileCompare.prepare(left: t.path("a"), right: t.path("c"), limits: limits, isPlaceholder: { _ in false })
        #expect(at != .tooLarge)
    }

    @Test("a lone CR ends a line in the content search and in the diff alike")
    func loneCR() {
        let text = "a\rb\rc"
        let searched = ContentSearch.lines(of: text).map(String.init)
        let (diffed, crlf) = TextDiff.split(text)
        #expect(searched == ["a", "b", "c"] && diffed == searched && !crlf)
        let d = TextDiff.diff(left: "a\rb", right: "a\nb")
        #expect(d.changeCount == 0 && !d.lineEndingsDiffer)
    }
}
