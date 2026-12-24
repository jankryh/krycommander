import Foundation

/// Moves many items inside one folder to new names. Swaps and cycles (a→b, b→a) and case-only renames go through
/// temporary names; a failure rolls the already moved items back (best effort).
enum BatchMove {
    struct Result { var done: [(from: URL, to: URL)] = []; var error: CoreError? }

    static func needsTemp(_ pairs: [(from: URL, to: URL)]) -> Bool {
        let sources = Set(pairs.map { FileInfo.fold($0.from.lastPathComponent) })
        return pairs.contains { sources.contains(FileInfo.fold($0.to.lastPathComponent)) }
    }

    static func perform(_ pairs: [(from: URL, to: URL)]) -> Result {
        let fm = FileManager()
        var r = Result()
        func move(_ a: URL, _ b: URL) throws(CoreError) { try fs(b.path) { try fm.moveItem(at: a, to: b) } }
        guard needsTemp(pairs) else {
            for p in pairs {
                do { try move(p.from, p.to); r.done.append(p) }
                catch { r.error = error; return rollback(r) }
            }
            return r
        }
        let tag = UUID().uuidString
        let temps = pairs.indices.map { pairs[$0].from.deletingLastPathComponent().appendingPathComponent(".krycommander-\(tag)-\($0)") }
        var inTemp: [Int] = []
        do {
            for i in pairs.indices { try move(pairs[i].from, temps[i]); inTemp.append(i) }
            for i in pairs.indices { try move(temps[i], pairs[i].to); r.done.append(pairs[i]); inTemp.removeAll { $0 == i } }
        } catch {
            r.error = error
            // shortcut: an item that cannot leave its temp name (disk gone mid-run) stays there and the error is reported; upgrade with a recovery journal.
            for i in inTemp.reversed() { try? move(temps[i], pairs[i].from) }
            return rollback(r)
        }
        return r
    }

    private static func rollback(_ r: Result) -> Result {
        var left = Result(); left.error = r.error
        for p in r.done.reversed() where (try? FileManager().moveItem(at: p.to, to: p.from)) == nil { left.done.insert(p, at: 0) }
        return left
    }
}
