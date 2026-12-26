import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct LocalizationTests {
    static func keys(_ lang: String) throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/\(lang).lproj/Localizable.strings")
        let text = try String(contentsOf: root, encoding: .utf8)
        let re = try NSRegularExpression(pattern: #"^"([^"]+)"\s*=\s*"((?:[^"\\]|\\.)*)";\s*$"#, options: .anchorsMatchLines)
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            String(text[Range($0.range(at: 1), in: text)!])
        }
    }

    @Test("X-AC-06 every CoreError key exists in en and cs; both files parse and have the same keys")
    func coverage() throws {
        let en = try Self.keys("en"), cs = try Self.keys("cs")
        #expect(!en.isEmpty && Set(en) == Set(cs) && Set(en).count == en.count)
        let errors: [CoreError] = [.notFound("x"), .permissionDenied("x"), .alreadyExists("x"), .destinationInsideSource("x"),
            .noOp, .typeMismatch("x"), .symlinkAtDestination("x"), .conflictExists("x"), .changedSinceReview("x"),
            .invalidName("x"), .verifyFailed("x"), .unsupported("x"), .io(path: "x", message: "y"),
            .changedSince("x"), .originalOccupied("x"), .missingInTrash("x"), .alreadyUndone("x"), .notUndoable("x"),
            .unsupportedArchive("x"), .corruptArchive("x"), .encryptedArchive("x"), .unsafeArchive("x"), .invalidMask("x"), .invalidServer("x"),
            .notEditable("x"), .changedOnDisk("x"), .invalidContent("x"), .selfTarget("x"),
            .invalidPattern("x"), .compareTargets("x"), .noTarget("x"), .invalidPlaceholder("x"), .placeholderQuoted("x"), .unsafeName("x"), .tooManyTargets(3),
            .ftpUnsupported, .unsafeSocketDir("x"), .invalidRemotePath("x"), .unaddressableName("x"), .corruptListing("x"), .corruptStatus("x"), .wouldDeleteAllCopies("x"), .invalidAutomationURL("x"), .automationNotAllowed("x"), .invalidSplit("x"), .invalidJoin("x"), .publishUnsupported("x")]
        #expect(Set(errors.map(\.localizationKey)) == Set(CoreError.allLocalizationKeys))
        for k in CoreError.allLocalizationKeys { #expect(en.contains(k) && cs.contains(k), "missing \(k)") }
    }
}
