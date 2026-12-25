import Foundation

/// Copies one file. `progress` gets the bytes copied so far and returns false to stop (pause waits inside it, cancel returns false).
/// Returns false when stopped early: a half-written destination may exist and the caller deals with it.
public protocol FileCopier: Sendable {
    /// `clone`: the plan asked for a copy-on-write clone (same clone-capable volume); best effort, never an error when it is not possible.
    func copy(_ from: URL, to: URL, clone: Bool, progress: @Sendable (Int64) -> Bool) throws(CoreError) -> Bool
}

/// Default (Linux, tests): one `copyItem`; the app uses `copyfile(3)` for metadata and per-chunk callbacks.
public struct FoundationCopier: FileCopier {
    public init() {}
    public func copy(_ from: URL, to: URL, clone: Bool, progress: @Sendable (Int64) -> Bool) throws(CoreError) -> Bool {
        guard progress(0) else { return false }
        try fs(to.path) { try FileManager().copyItem(at: from, to: to) }
        _ = progress((try? FileInfo.read(to).mark.size) ?? 0)
        return true
    }
}
