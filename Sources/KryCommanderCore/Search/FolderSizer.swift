import Foundation

public struct FolderSize: Sendable, Equatable {
    public var bytes: Int64, files: Int, partial: Bool
}

/// On-demand recursive folder size (computed only when asked). Cache key = the folder's `FileMark`.
public actor FolderSizer {
    private var cache: [String: (mark: FileMark, size: FolderSize)] = [:]
    public init() {}

    /// Cached value if the folder's mark is unchanged (used by sorting by size).
    public func known(_ folder: URL) -> FolderSize? {
        guard let c = cache[folder.path], (try? FileMark.of(folder)) == c.mark else { return nil }
        return c.size
    }

    /// Throws `CancellationError` when the surrounding task is cancelled. No symlink following;
    /// each (device, inode) of a regular file counts once; unreadable subfolders set `partial`.
    public func size(of folder: URL) async throws -> FolderSize {
        if let k = known(folder) { return k }
        let mark = try FileMark.of(folder)
        let work = Task.detached { try Self.walk(folder) }
        let size = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        cache[folder.path] = (mark, size)
        return size
    }

    private static func walk(_ root: URL) throws -> FolderSize {
        var out = FolderSize(bytes: 0, files: 0, partial: false)
        var seen = Set<String>()
        var stack = [root]
        let fm = FileManager()
        while let dir = stack.popLast() {
            try Task.checkCancellation()
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { out.partial = true; continue }
            for n in names {
                let u = dir.appendingPathComponent(n)
                guard let info = try? FileInfo.read(u) else { out.partial = true; continue }
                switch info.kind {
                case .directory: stack.append(u)
                case .symlink: break
                case .file:
                    if seen.insert("\(info.mark.device):\(info.mark.inode)").inserted {
                        out.bytes += info.mark.size; out.files += 1
                    }
                }
            }
        }
        return out
    }
}
