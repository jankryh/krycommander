import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14UserCommandTargetTests {
    func entry(_ p: String) -> Entry {
        Entry(url: URL(fileURLWithPath: p), name: (p as NSString).lastPathComponent, kind: .file, size: 1,
              modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false, mark: .none)
    }
    let folder = URL(fileURLWithPath: "/f"), other = URL(fileURLWithPath: "/o")

    @Test("V14-AC-26 targets come from the pane's mode; archive active pane is refused; archive other pane has no %o")
    func targets() throws {
        let a = entry("/f/a"), b = entry("/f/b")
        let c = try ExpandContext.forPanes(cursor: a, targets: [a, b], hasMarks: true, folder: folder,
                                           activeIsArchive: false, otherFolder: other, otherIsLocal: true)
        #expect(c.cursor == a.url && c.marked == [a.url, b.url] && c.otherFolder == other)
        let n = try ExpandContext.forPanes(cursor: a, targets: [a], hasMarks: false, folder: folder,
                                           activeIsArchive: false, otherFolder: other, otherIsLocal: false)
        #expect(n.marked.isEmpty && n.otherFolder == nil)
        #expect(throws: CoreError.noTarget("%o")) { try UserCommand.expand("ls %o", context: n) }
        #expect(throws: CoreError.self) {
            try ExpandContext.forPanes(cursor: a, targets: [a], hasMarks: false, folder: folder,
                                       activeIsArchive: true, otherFolder: other, otherIsLocal: true)
        }
    }

    @Test("owner falls back to the uid number when the account name is missing")
    func ownerFallback() {
        #expect(FileInfo.owner(from: [.ownerAccountName: "jan", .ownerAccountID: NSNumber(value: 501)]) == "jan")
        #expect(FileInfo.owner(from: [.ownerAccountID: NSNumber(value: 501)]) == "501")
        #expect(FileInfo.owner(from: [:]) == nil)
    }
}
