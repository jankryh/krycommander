import Foundation

/// Typed errors of the Core. Payloads are paths/names; UI text comes from `localizationKey`.
public enum CoreError: Error, Sendable, Codable, Equatable {
    case notFound(String)
    case permissionDenied(String)
    case alreadyExists(String)
    case destinationInsideSource(String)
    case noOp
    case typeMismatch(String)
    case symlinkAtDestination(String)
    case conflictExists(String)
    case changedSinceReview(String)
    case invalidName(String)
    case verifyFailed(String)
    case unsupported(String)
    case io(path: String, message: String)
    // M2: undo and archives
    case changedSince(String)
    case originalOccupied(String)
    case missingInTrash(String)
    case alreadyUndone(String)
    case notUndoable(String)
    case unsupportedArchive(String)
    case corruptArchive(String)
    // 1.3: archives beyond ZIP
    case encryptedArchive(String)
    case unsafeArchive(String)
    // 1.3: Multi-Rename (payload = what is wrong and where)
    case invalidMask(String)
    // 1.3: network locations (payload = the text the user typed, never a password)
    case invalidServer(String)
    // M3: guarded editing
    case notEditable(String)
    case changedOnDisk(String)
    case invalidContent(String)
    // M1-AC-34: copy into the folder the source already lives in under stopOnConflict (payload = suggested name)
    case selfTarget(String)
    // 1.4: content search (payload = the pattern the user typed)
    case invalidPattern(String)
    // 1.4: compare targets (payload = what is wrong with the choice)
    case compareTargets(String)
    // 1.4: user commands (payloads: the placeholder with nothing to stand for / the bad placeholder and its position)
    case noTarget(String)
    case invalidPlaceholder(String)
    case placeholderQuoted(String)   // 1.6: a value placeholder inside the command line's own quotes
    case unsafeName(String)          // 1.6: a file name with $, ` or = is not passed to a shell command
    case tooManyTargets(Int)         // 1.6: the values exceed the argument limit (payload = number of %s items)
    // 1.5: SFTP (payloads: the path or name concerned; ftpUnsupported has none)
    case ftpUnsupported
    case unsafeSocketDir(String)
    case invalidRemotePath(String)
    case unaddressableName(String)
    case corruptListing(String)
    // 1.5: git status output that does not parse; the duplicate finder refusing to empty a group (payload = group label)
    case corruptStatus(String)
    case wouldDeleteAllCopies(String)
    // 1.5: split / join refused (payload = file name)
    case invalidSplit(String)
    case invalidJoin(String)
    // 1.5: the destination file system can neither hard-link nor rename exclusively (payload = the output path)
    case publishUnsupported(String)
    // 1.5: automation URL refused (payload = the reason) / a command id outside the whitelist (payload = the id)
    case invalidAutomationURL(String)
    case automationNotAllowed(String)

    public var localizationKey: String {
        switch self {
        case .notFound: "error.notFound"
        case .permissionDenied: "error.permissionDenied"
        case .alreadyExists: "error.alreadyExists"
        case .destinationInsideSource: "error.destinationInsideSource"
        case .noOp: "error.noOp"
        case .typeMismatch: "error.typeMismatch"
        case .symlinkAtDestination: "error.symlinkAtDestination"
        case .conflictExists: "error.conflictExists"
        case .changedSinceReview: "error.changedSinceReview"
        case .invalidName: "error.invalidName"
        case .verifyFailed: "error.verifyFailed"
        case .unsupported: "error.unsupported"
        case .io: "error.io"
        case .changedSince: "error.changedSince"
        case .originalOccupied: "error.originalOccupied"
        case .missingInTrash: "error.missingInTrash"
        case .alreadyUndone: "error.alreadyUndone"
        case .notUndoable: "error.notUndoable"
        case .unsupportedArchive: "error.unsupportedArchive"
        case .corruptArchive: "error.corruptArchive"
        case .encryptedArchive: "error.encryptedArchive"
        case .unsafeArchive: "error.unsafeArchive"
        case .invalidMask: "error.invalidMask"
        case .invalidServer: "error.invalidServer"
        case .notEditable: "error.notEditable"
        case .changedOnDisk: "error.changedOnDisk"
        case .invalidContent: "error.invalidContent"
        case .selfTarget: "error.selfTarget"
        case .invalidPattern: "error.invalidPattern"
        case .compareTargets: "error.compareTargets"
        case .noTarget: "error.noTarget"
        case .invalidPlaceholder: "error.invalidPlaceholder"
        case .placeholderQuoted: "error.placeholderQuoted"
        case .unsafeName: "error.unsafeName"
        case .tooManyTargets: "error.tooManyTargets"
        case .ftpUnsupported: "network.error.ftpUnsupported"
        case .unsafeSocketDir: "error.unsafeSocketDir"
        case .invalidRemotePath: "error.invalidRemotePath"
        case .unaddressableName: "error.unaddressableName"
        case .corruptListing: "error.corruptListing"
        case .corruptStatus: "error.corruptStatus"
        case .wouldDeleteAllCopies: "error.wouldDeleteAllCopies"
        case .invalidSplit: "error.invalidSplit"
        case .invalidJoin: "error.invalidJoin"
        case .publishUnsupported: "error.publishUnsupported"
        case .invalidAutomationURL: "error.invalidAutomationURL"
        case .automationNotAllowed: "error.automationNotAllowed"
        }
    }

    /// Every key `localizationKey` can return (used by the localization coverage test).
    public static let allLocalizationKeys: [String] = [
        "error.notFound", "error.permissionDenied", "error.alreadyExists", "error.destinationInsideSource",
        "error.noOp", "error.typeMismatch", "error.symlinkAtDestination", "error.conflictExists",
        "error.changedSinceReview", "error.invalidName", "error.verifyFailed", "error.unsupported", "error.io",
        "error.changedSince", "error.originalOccupied", "error.missingInTrash", "error.alreadyUndone", "error.notUndoable",
        "error.unsupportedArchive", "error.corruptArchive", "error.encryptedArchive", "error.unsafeArchive", "error.invalidMask", "error.invalidServer",
        "error.notEditable", "error.changedOnDisk", "error.invalidContent", "error.selfTarget",
        "error.invalidPattern", "error.compareTargets", "error.noTarget", "error.invalidPlaceholder", "error.placeholderQuoted", "error.unsafeName", "error.tooManyTargets",
        "network.error.ftpUnsupported", "error.unsafeSocketDir", "error.invalidRemotePath", "error.unaddressableName", "error.corruptListing",
        "error.corruptStatus", "error.wouldDeleteAllCopies", "error.invalidAutomationURL", "error.automationNotAllowed",  "error.invalidSplit", "error.invalidJoin",
        "error.publishUnsupported",
    ]

    /// Path or name the error is about (nil for `.noOp`).
    public var subject: String? {
        switch self {
        case .noOp, .ftpUnsupported: nil
        case .notFound(let p), .permissionDenied(let p), .alreadyExists(let p), .destinationInsideSource(let p),
             .typeMismatch(let p), .symlinkAtDestination(let p), .conflictExists(let p),
             .changedSinceReview(let p), .invalidName(let p), .verifyFailed(let p), .unsupported(let p),
             .changedSince(let p), .originalOccupied(let p), .missingInTrash(let p), .alreadyUndone(let p),
             .notUndoable(let p), .unsupportedArchive(let p), .corruptArchive(let p), .encryptedArchive(let p), .unsafeArchive(let p), .invalidMask(let p), .invalidServer(let p),
             .notEditable(let p), .changedOnDisk(let p), .invalidContent(let p), .selfTarget(let p),
             .invalidPattern(let p), .compareTargets(let p), .noTarget(let p), .invalidPlaceholder(let p), .placeholderQuoted(let p), .unsafeName(let p),
             .unsafeSocketDir(let p), .invalidRemotePath(let p), .unaddressableName(let p), .corruptListing(let p),
             .corruptStatus(let p), .wouldDeleteAllCopies(let p), .invalidAutomationURL(let p), .automationNotAllowed(let p), .invalidSplit(let p), .invalidJoin(let p), .publishUnsupported(let p): p
        case .io(let p, _): p
        case .tooManyTargets(let n): String(n)
        }
    }

    static func from(_ error: any Error, path: String) -> CoreError {
        if let e = error as? CoreError { return e }
        let ns = error as NSError
        switch ns.code {
        case 4, 260: return .notFound(path)
        case 257, 513: return .permissionDenied(path)
        case 516: return .alreadyExists(path)
        default: return .io(path: path, message: ns.localizedDescription)
        }
    }
}

/// Runs a throwing Foundation call and maps its error to `CoreError`.
func fs<T>(_ path: String, _ body: () throws -> T) throws(CoreError) -> T {
    do { return try body() } catch { throw CoreError.from(error, path: path) }
}
