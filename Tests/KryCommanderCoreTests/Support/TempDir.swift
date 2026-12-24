import Foundation
@testable import KryCommanderCore

enum Fixture {
    case file(String, modified: Date? = nil)
    case bytes(Int, modified: Date? = nil)
    case symlink(String)
    case folder
}

/// Per-test temp folder `krycommander-tests-<UUID>`; removes only itself.
final class TempDir: @unchecked Sendable {   // test helper, owned by a single test
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("krycommander-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    static func make(_ items: [String: Fixture] = [:]) throws -> TempDir {
        let t = try TempDir()
        for (path, f) in items.sorted(by: { $0.key < $1.key }) { try t.add(path, f) }
        return t
    }

    func add(_ path: String, _ f: Fixture) throws {
        let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
        let u = url.appendingPathComponent(clean)
        let fm = FileManager.default
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch f {
        case .file(let s, let m): try s.write(to: u, atomically: true, encoding: .utf8); try stamp(u, m)
        case .bytes(let n, let m): try Data(repeating: 7, count: n).write(to: u); try stamp(u, m)
        case .symlink(let target): try fm.createSymbolicLink(atPath: u.path, withDestinationPath: target)
        case .folder: try fm.createDirectory(at: u, withIntermediateDirectories: true)
        }
    }

    private func stamp(_ u: URL, _ m: Date?) throws {
        if let m { try FileManager.default.setAttributes([.modificationDate: m], ofItemAtPath: u.path) }
    }

    func path(_ rel: String) -> URL { url.appendingPathComponent(rel) }
    func read(_ rel: String) -> String? { try? String(contentsOf: path(rel), encoding: .utf8) }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: path(rel).path) }
    func names(_ rel: String = "") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path(rel).path)) ?? []).sorted()
    }
    func mtime(_ rel: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path(rel).path))?[.modificationDate] as? Date
    }
}

/// Trash double: moves items into `<root>/.Trash/`, can be told to fail for given paths.
final class FolderTrash: Trash, @unchecked Sendable {   // test double guarded by a lock
    let dir: URL
    private let lock = NSLock()
    private let failing: Set<String>
    private var recorded: [[URL]] = []
    init(root: URL, failing: Set<String> = []) {
        dir = root.appendingPathComponent(".Trash"); self.failing = failing
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    var calls: [[URL]] { lock.withLock { recorded } }
    func trash(_ urls: [URL]) async throws -> [URL: URL] { try lock.withLock { try trashSync(urls) } }
    private func trashSync(_ urls: [URL]) throws -> [URL: URL] {
        recorded.append(urls)
        var map: [URL: URL] = [:]
        for u in urls {
            if failing.contains(u.path) { throw CocoaError(.fileWriteNoPermission) }
            var t = dir.appendingPathComponent(u.lastPathComponent), n = 2
            while FileManager.default.fileExists(atPath: t.path) {
                t = dir.appendingPathComponent("\(u.lastPathComponent) \(n)"); n += 1
            }
            try FileManager.default.moveItem(at: u, to: t)
            map[u] = t
        }
        return map
    }
}

/// Forces "another volume" for paths under the given prefixes.
struct FakeVolumes: VolumeResolver {
    let other: [String]
    func volume(of url: URL) throws -> UInt64 {
        other.contains { url.path.hasPrefix($0) } ? 999 : try DeviceVolumeResolver().volume(of: url)
    }
}

final class SteppingClock: Clock, @unchecked Sendable {   // test double guarded by a lock
    private let lock = NSLock()
    private var t: Date
    private let step: TimeInterval
    init(start: Date = Date(timeIntervalSince1970: 1_000_000), step: TimeInterval = 1) { t = start; self.step = step }
    func now() -> Date { lock.withLock { defer { t += step }; return t } }
}

/// Collects progress snapshots from the `@Sendable` callback.
final class ProgressLog: @unchecked Sendable {   // lock-guarded test helper
    private let lock = NSLock()
    private var items: [OperationProgress] = []
    var all: [OperationProgress] { lock.withLock { items } }
    var callback: @Sendable (OperationProgress) -> Void { { [self] p in lock.withLock { items.append(p) } } }
}

let tOld = Date(timeIntervalSince1970: 1_500_000_000)
let tMid = Date(timeIntervalSince1970: 1_600_000_000)
let tNew = Date(timeIntervalSince1970: 1_700_000_000)
