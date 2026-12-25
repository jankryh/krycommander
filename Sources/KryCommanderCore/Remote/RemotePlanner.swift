import Foundation

/// A remote item the user picked (or the planner met while expanding a folder).
public struct RemoteTarget: Sendable, Equatable {
    public let path: RemotePath, kind: EntryKind, size: Int64, modified: Date, safety: RemoteNameSafety
    public var name: String { path.name }
    public init(path: RemotePath, kind: EntryKind, size: Int64, modified: Date, safety: RemoteNameSafety) {
        self.path = path; self.kind = kind; self.size = size; self.modified = modified; self.safety = safety
    }
    public init(dir: RemotePath, item: RemoteItem) throws(CoreError) {
        self.init(path: try dir.appending(item.name), kind: item.kind, size: item.size, modified: item.modified, safety: item.safety)
    }
}

public protocol RemoteLister: Sendable {
    func list(_ path: RemotePath) async throws -> SFTPListing.Result
}
/// Lists and runs sftp batches over one server connection. `SFTPSession` is the real one; tests inject a fake.
public protocol RemoteTransport: RemoteLister {
    /// One batch; throws `SSHFailure` when sftp fails, `CancellationError` when the task was cancelled (the process is killed).
    func run(_ commands: [SFTPCommand]) async throws
}

public struct SSHFailure: Error, Sendable, Equatable {
    public let error: SSHError, path: String
    public init(_ error: SSHError, path: String = "") { self.error = error; self.path = path }
}

public enum RemoteKind: String, Sendable, Codable { case download, upload, rename, mkdir, delete }
public enum RemoteConflict: String, Sendable, Codable { case skip, overwrite }

public struct RemoteExclusion: Sendable, Equatable {
    public enum Reason: String, Sendable { case symlink, special, unaddressable, ambiguous, invalidLocalName, tooLong, exists, typeConflict }
    public let name: String, reason: Reason
}

public struct RemoteStep: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case localFolder(URL)                                  // inside staging
        case download(remote: RemotePath, local: URL, bytes: Int64)
        case remoteFolder(RemotePath)
        case upload(local: URL, part: RemotePath, final: RemotePath, bytes: Int64, replacing: Bool)
        case rename(RemotePath, RemotePath)
        case remove(RemotePath, bytes: Int64), removeFolder(RemotePath)
    }
    public let kind: Kind
    /// Index of the top-level item the step belongs to (a failure fails that item only).
    public let group: Int
}

/// What is published after a download: the staged top-level folder or file and how a name clash at the destination is settled.
public struct RemotePublish: Sendable, Equatable {
    public let group: Int, stagedName: String, resolution: Resolution
    public var finalName: String { if case .rename(let n) = resolution { n } else { stagedName } }
}

/// The reviewed plan of one remote operation. Executed only by `RemoteExecutor`.
public struct RemotePlan: Sendable {
    public let id = UUID()
    public let kind: RemoteKind
    public let server: RemoteServer
    public var steps: [RemoteStep] = []
    /// Top-level items for the review sheet (display text).
    public var items: [String] = []
    public var excluded: [RemoteExclusion] = []
    public var totals = Totals()
    /// Remote data is destroyed (delete, overwrite): the review says so and Return does not confirm.
    public var isPermanent = false
    public var staging: URL?
    public var destinationFolder: URL?
    public var publish: [RemotePublish] = []
}

public enum RemotePlanner {
    public static let maxItems = 100_000, maxDepth = 64
    static func partName(_ name: String) -> String { "." + name + ".kcpart" }

    // MARK: download

    /// Remote items → one `get` per file into a fresh staging folder inside `dest` (same volume, so publishing is a rename).
    /// Symlinks, ambiguous and unaddressable names are excluded with a reason; destination clashes follow `policy` like a local copy
    /// (a folder is replaced or kept-both as a whole, never merged).
    public static func download(_ targets: [RemoteTarget], to dest: URL, server: RemoteServer, lister: any RemoteLister,
                                policy: ConflictPolicy = .skip, localNames: ((URL) -> Set<String>)? = nil) async throws -> RemotePlan {
        var plan = RemotePlan(kind: .download, server: server)
        let staging = dest.appendingPathComponent(".krycommander-" + UUID().uuidString)
        plan.staging = staging; plan.destinationFolder = dest
        var taken = (localNames ?? ConflictResolver.foldedNames)(dest), count = 0
        for t in targets {
            if let why = refusal(t) { plan.excluded.append(.init(name: RemoteName.escaped(t.name), reason: why)); continue }
            if (try? Naming.validate(t.name, existing: [])) == nil { plan.excluded.append(.init(name: t.name, reason: .invalidLocalName)); continue }
            let group = plan.publish.count
            var resolution = Resolution.create
            if taken.contains(FileInfo.fold(t.name)) {
                let existing = try? FileInfo.read(dest.appendingPathComponent(t.name))
                switch policy {
                case .stopOnConflict: throw CoreError.conflictExists(dest.appendingPathComponent(t.name).path)
                case .skip: resolution = .skip
                case .keepBoth: let n = Naming.uniqueName(t.name, folded: taken); resolution = .rename(to: n); taken.insert(FileInfo.fold(n))
                case .replaceAll, .replaceOlder:
                    guard let e = existing, e.kind != .symlink else { throw CoreError.symlinkAtDestination(dest.appendingPathComponent(t.name).path) }
                    resolution = policy == .replaceOlder && e.mark.modified >= t.modified ? .skip : .replace(existing: e.mark)
                }
            } else { taken.insert(FileInfo.fold(t.name)) }
            plan.items.append(RemoteName.escaped(t.name))
            plan.publish.append(RemotePublish(group: group, stagedName: t.name, resolution: resolution))
            if resolution == .skip { continue }
            // expand
            let root = staging.appendingPathComponent(t.name)
            if t.kind == .directory {
                plan.steps.append(.init(kind: .localFolder(root), group: group))
                var stack: [(RemotePath, URL, Int)] = [(t.path, root, 0)]
                while let (rp, lp, depth) = stack.popLast() {
                    guard depth < maxDepth else { throw CoreError.unsupported(rp.path) }
                    let listing = try await lister.list(rp)
                    for item in listing.items.sorted(by: { $0.name < $1.name }) {
                        count += 1
                        if count > maxItems { throw CoreError.unsupported(rp.path) }
                        let child = try rp.appending(item.name), ct = RemoteTarget(path: child, kind: item.kind, size: item.size, modified: item.modified, safety: item.safety)
                        if let why = refusal(ct) { plan.excluded.append(.init(name: RemoteName.escaped(child.path), reason: why)); continue }
                        if (try? Naming.validate(item.name, existing: [])) == nil { plan.excluded.append(.init(name: child.path, reason: .invalidLocalName)); continue }
                        let local = lp.appendingPathComponent(item.name)
                        if item.kind == .directory {
                            plan.steps.append(.init(kind: .localFolder(local), group: group)); stack.append((child, local, depth + 1))
                        } else {
                            plan.steps.append(.init(kind: .download(remote: child, local: local, bytes: item.size), group: group))
                            plan.totals.items += 1; plan.totals.bytes += item.size
                        }
                    }
                }
            } else {
                plan.steps.append(.init(kind: .download(remote: t.path, local: root, bytes: t.size), group: group))
                plan.totals.items += 1; plan.totals.bytes += t.size
            }
        }
        return plan
    }

    private static func refusal(_ t: RemoteTarget) -> RemoteExclusion.Reason? {
        if t.safety == .special { return .special }
        if t.safety == .unaddressable { return .unaddressable }
        if t.safety == .ambiguous { return .ambiguous }
        return t.kind == .symlink ? .symlink : nil
    }

    // MARK: upload

    /// Local items → `mkdir` / `put` to `.<name>.kcpart` / `rename` per file. An existing remote name is skipped, or with
    /// `.overwrite` removed right before the rename (the plan is then permanent).
    public static func upload(_ sources: [URL], to dest: RemotePath, server: RemoteServer, lister: any RemoteLister,
                              conflict: RemoteConflict = .skip) async throws -> RemotePlan {
        var plan = RemotePlan(kind: .upload, server: server)
        var count = 0
        func existing(_ dir: RemotePath) async throws -> [String: EntryKind] {
            Dictionary(try await lister.list(dir).items.map { ($0.name, $0.kind) }, uniquingKeysWith: { a, _ in a })
        }
        let top = try await existing(dest)
        for (group, src) in sources.enumerated() {
            let name = src.lastPathComponent
            plan.items.append(name)
            let info: FileInfo
            do { info = try FileInfo.read(src) } catch { plan.excluded.append(.init(name: name, reason: .special)); continue }
            var stack: [(URL, FileInfo, RemotePath, [String: EntryKind]?, Int)] = [(src, info, dest, top, 0)]
            while let (url, fi, parent, names, depth) = stack.popLast() {
                let n = url.lastPathComponent
                count += 1
                if count > maxItems || depth > maxDepth { throw CoreError.unsupported(url.path) }
                if n.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) { plan.excluded.append(.init(name: RemoteName.escaped(n), reason: .unaddressable)); continue }
                if n.utf8.count + 8 > 255 { plan.excluded.append(.init(name: n, reason: .tooLong)); continue }
                let remote = try parent.appending(n)
                let type = (try? FileManager().attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
                switch fi.kind {
                case .symlink: plan.excluded.append(.init(name: n, reason: .symlink))
                case .file where type != .typeRegular: plan.excluded.append(.init(name: n, reason: .special))
                case .file:
                    let there = names?[n]
                    if there == .directory { plan.excluded.append(.init(name: n, reason: .typeConflict)); continue }
                    if there != nil && conflict == .skip { plan.excluded.append(.init(name: n, reason: .exists)); continue }
                    plan.steps.append(.init(kind: .upload(local: url, part: try parent.appending(partName(n)), final: remote, bytes: fi.mark.size, replacing: there != nil), group: group))
                    plan.totals.items += 1; plan.totals.bytes += fi.mark.size
                    if there != nil { plan.isPermanent = true }
                case .directory:
                    let there = names?[n]
                    if there != nil && there != .directory { plan.excluded.append(.init(name: n, reason: .typeConflict)); continue }
                    var childNames: [String: EntryKind]?
                    if there == nil { plan.steps.append(.init(kind: .remoteFolder(remote), group: group)); childNames = nil }
                    else { childNames = try await existing(remote) }
                    let kids = try fs(url.path) { try FileManager().contentsOfDirectory(atPath: url.path) }.sorted(by: >)   // popLast = ascending
                    for k in kids {
                        let ku = url.appendingPathComponent(k)
                        if let ki = try? FileInfo.read(ku) { stack.append((ku, ki, remote, childNames ?? [:], depth + 1)) }
                    }
                }
            }
        }
        return plan
    }

    // MARK: rename, New Folder, delete

    /// A plain remote name: no `/`, not `.` / `..`, no control characters, at most 255 bytes.
    static func validate(_ name: String, existing: Set<String>) throws(CoreError) {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.utf8.count > 255
            || name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { throw .invalidName(name) }
        if existing.contains(name) { throw .alreadyExists(name) }
    }

    public static func rename(_ t: RemoteTarget, to newName: String, server: RemoteServer, lister: any RemoteLister) async throws -> RemotePlan {
        if t.safety != .ok { throw CoreError.unaddressableName(RemoteName.escaped(t.name)) }
        if t.path.isRoot { throw CoreError.invalidRemotePath("/") }
        let dir = t.path.parent
        let names = Set(try await lister.list(dir).items.map(\.name))
        try validate(newName, existing: names.subtracting([t.name]).union(newName == t.name ? [newName] : []))
        var plan = RemotePlan(kind: .rename, server: server)
        plan.items = [t.name + " → " + newName]
        plan.steps = [.init(kind: .rename(t.path, try dir.appending(newName)), group: 0)]
        plan.totals = Totals(items: 1, bytes: 0)
        return plan
    }

    public static func mkdir(_ name: String, in dir: RemotePath, server: RemoteServer, lister: any RemoteLister) async throws -> RemotePlan {
        let names = Set(try await lister.list(dir).items.map(\.name))
        try validate(name, existing: names)
        var plan = RemotePlan(kind: .mkdir, server: server)
        plan.items = [name]
        plan.steps = [.init(kind: .remoteFolder(try dir.appending(name)), group: 0)]
        plan.totals = Totals(items: 1, bytes: 0)
        return plan
    }

    /// A FIFO / socket is "unsupported" (its kind); any other unsafe name is "unaddressable".
    private static func deleteRefusal(_ safety: RemoteNameSafety, _ name: String) -> CoreError {
        safety == .special ? .unsupported(RemoteName.escaped(name)) : .unaddressableName(RemoteName.escaped(name))
    }

    /// Folders are expanded bottom-up (`rm` the files, then `rmdir` the folder). `/`, the login folder and any item whose name
    /// cannot be addressed are refused. Symlinks are removed as links, never followed.
    public static func delete(_ targets: [RemoteTarget], server: RemoteServer, login: RemotePath, lister: any RemoteLister) async throws -> RemotePlan {
        var plan = RemotePlan(kind: .delete, server: server)
        plan.isPermanent = true
        var count = 0
        for (group, t) in targets.enumerated() {
            if t.path.isRoot || t.path == login { throw CoreError.invalidRemotePath(t.path.path) }
            if t.safety != .ok { throw Self.deleteRefusal(t.safety, t.name) }
            plan.items.append(RemoteName.escaped(t.name))
            // post-order walk: children first
            var order: [RemoteStep] = []
            var stack: [(RemoteTarget, Int)] = [(t, 0)]
            while let (cur, depth) = stack.popLast() {
                count += 1
                if count > maxItems || depth > maxDepth { throw CoreError.unsupported(cur.path.path) }
                if cur.kind == .directory {
                    order.append(.init(kind: .removeFolder(cur.path), group: group))
                    for item in try await lister.list(cur.path).items {
                        if item.safety != .ok { throw Self.deleteRefusal(item.safety, item.name) }
                        stack.append((try RemoteTarget(dir: cur.path, item: item), depth + 1))
                    }
                } else {
                    order.append(.init(kind: .remove(cur.path, bytes: cur.size), group: group))
                    plan.totals.items += 1; plan.totals.bytes += cur.size
                }
            }
            plan.steps += order.reversed()      // a folder's rmdir comes after everything inside it
        }
        return plan
    }
}
