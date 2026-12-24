import Foundation

/// FileMerge through `opendiff` (V13-AC-49): two paths as separate arguments, never through a shell.
public enum ExternalDiff {
    public static let tool = "/usr/bin/opendiff"

    public static func command(left: URL, right: URL) -> [String] { [tool, left.path, right.path] }

    /// Both files are text (`PreviewKind.detect` on the first 8 KiB) and the tool exists (`toolExists` is injected).
    public static func isAvailable(left: URL, right: URL,
                                   toolExists: (String) -> Bool = { FileManager().isExecutableFile(atPath: $0) }) -> Bool {
        guard toolExists(tool) else { return false }
        return [left, right].allSatisfy { u in
            let head = (try? FileChunkReader().read(u, offset: 0, length: 8192)) ?? Data()
            switch PreviewKind.detect(url: u, head: head) {
            case .binary, .unsupported, .image, .pdf: return false
            default: return true
            }
        }
    }
}
