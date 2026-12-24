import Foundation

public struct SearchHit: Sendable, Equatable { public let url: URL, kind: EntryKind }

public enum SearchEvent: Sendable, Equatable {
    case hit(SearchHit)
    case truncated          // the `limit` was reached; the stream ends right after
}

/// Recursive filename search (substring or glob, case/diacritic-insensitive). Never follows symlinks.
public enum FilenameSearch {
    public static func search(root: URL, query: String, showHidden: Bool = false,
                              limit: Int = 1_000) -> AsyncThrowingStream<SearchEvent, any Error> {
        AsyncThrowingStream { cont in
            let task = Task.detached {
                let truncated = walk(root: root, query: query, showHidden: showHidden, limit: limit,
                                     shouldStop: { Task.isCancelled }, emit: { cont.yield(.hit($0)) })
                if Task.isCancelled { cont.finish(throwing: CancellationError()); return }
                if truncated { cont.yield(.truncated) }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Synchronous walk (testable without concurrency). Returns true when it stopped at `limit`.
    static func walk(root: URL, query: String, showHidden: Bool, limit: Int,
                     shouldStop: () -> Bool, emit: (SearchHit) -> Void) -> Bool {
        let q = FilterQuery(query)
        let fm = FileManager()
        var stack = [root], found = 0
        while let dir = stack.popLast() {
            if shouldStop() { return false }
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }   // unreadable: skipped
            var subdirs: [URL] = []
            for n in names.sorted() {
                if !showHidden, n.hasPrefix(".") { continue }
                let u = dir.appendingPathComponent(n)
                guard let info = try? FileInfo.read(u) else { continue }
                if q.matches(n) {
                    emit(SearchHit(url: u, kind: info.kind)); found += 1
                    if found >= limit { return true }
                }
                if info.kind == .directory { subdirs.append(u) }      // symlinks are listed but never entered
            }
            stack.append(contentsOf: subdirs.reversed())
        }
        return false
    }
}
