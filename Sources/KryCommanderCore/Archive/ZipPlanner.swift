import Foundation

/// Exact argv for the system tools (no shell string). ADR 0002.
public struct ZipCommand: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    public let cwd: URL?
    /// Extra environment for the process (tar: `LC_ALL`, `COPYFILE_DISABLE`).
    public let environment: [String: String]
    public init(executable: String, arguments: [String], cwd: URL?, environment: [String: String] = [:]) {
        self.executable = executable; self.arguments = arguments; self.cwd = cwd; self.environment = environment
    }
    public var argv: [String] { [executable] + arguments }

    /// Finder-style compress: `ditto -c -k --keepParent <src…> <archive>`.
    public static func create(sources: [URL], archive: URL) -> ZipCommand {
        ZipCommand(executable: "/usr/bin/ditto", arguments: ["-c", "-k", "--keepParent"] + sources.map(\.path) + [archive.path], cwd: nil)
    }
    /// `unzip -qq <zip> [members…] -d <staging>`; glob characters in member names are escaped.
    public static func extract(archive: URL, members: [String], into staging: URL) -> ZipCommand {
        ZipCommand(executable: "/usr/bin/unzip", arguments: ["-qq", archive.path] + members.map(escapeGlob) + ["-d", staging.path], cwd: nil)
    }
    /// `zip -r -q <archive> <names…>` run inside `cwd` (names are relative to it).
    public static func insert(archive: URL, names: [String], cwd: URL) -> ZipCommand {
        ZipCommand(executable: "/usr/bin/zip", arguments: ["-r", "-y", "-q", archive.path, "--"] + names, cwd: cwd)
    }
    public static func escapeGlob(_ s: String) -> String {
        var o = ""; for c in s { if "[]*?\\".contains(c) { o.append("\\") }; o.append(c) }; return o
    }
}

public enum ZipExclusion: String, Sendable, Equatable { case unsafe, encrypted }
public struct ZipSkipped: Sendable, Equatable { public let name: String, reason: ZipExclusion }

public struct ZipPlan: Sendable {
    public enum Kind: Sendable { case create, extract, insert }
    public let kind: Kind
    public let operation: OperationPlan          // what the review sheet shows and the journal records
    public let archive: URL                      // create: new archive; extract/insert: the existing one
    public let destination: URL                  // folder receiving the archive / extracted items
    public let command: ZipCommand?              // nil for extract/insert: built at run time against the staging folder
    public let members: [String]                 // extract: explicit member list; insert: names added to the archive
    public let outputs: [String]                 // extract: top-level names created in `destination`
    public let skipped: [ZipSkipped]
    public let expected: [String]                // insert: every member the new central directory must list
    public let additions: [String: URL]          // insert: archive name → source on disk
    public let archiveMark: FileMark             // extract/insert: re-checked right before running
    public let format: ArchiveFormat             // create: format to write; extract: format of `archive`
}

public struct ZipPlanner: Sendable {
    public init() {}

    /// Create plan: unique archive name `<first source or "Archive">.<ext>` in `folder` (`Archive 2.tar.xz`, not `Archive.tar 2.xz`).
    /// Non-ZIP formats run `tar` inside the sources' common parent, so every source must live in one folder.
    public func create(_ sources: [URL], in folder: URL, name: String? = nil, format: ArchiveFormat = .zip) throws(CoreError) -> ZipPlan {
        guard !sources.isEmpty else { throw .noOp }
        guard format.canCreate else { throw .unsupportedArchive(format.fileExtension) }
        let parent = sources[0].deletingLastPathComponent()
        if format != .zip, sources.contains(where: { $0.deletingLastPathComponent().path != parent.path }) {
            throw .unsupported("sources in different folders")
        }
        let taken = Naming.foldedSet(Set((try? FileManager().contentsOfDirectory(atPath: folder.path)) ?? []))
        let base = name ?? (sources.count == 1 ? sources[0].lastPathComponent : "Archive")
        var file = "\(base).\(format.fileExtension)", n = 2
        while taken.contains(FileInfo.fold(file)) { file = "\(base) \(n).\(format.fileExtension)"; n += 1 }
        let archive = folder.appendingPathComponent(file)
        var nodes: [PlannedNode] = []
        for (g, s) in sources.enumerated() {
            let info = try FileInfo.read(s)
            nodes.append(PlannedNode(source: s, destination: archive, kind: info.kind, sourceMark: info.mark,
                                     resolution: .create, bytes: info.mark.size, items: 1, group: g))
        }
        let op = OperationPlan(kind: .zipCreate, policy: .stopOnConflict, destinationFolder: folder, topLevel: nodes,
                               nodes: nodes, strategy: nil)
        return ZipPlan(kind: .create, operation: op, archive: archive, destination: folder,
                       command: format == .zip ? .create(sources: sources, archive: archive) : nil, members: [],
                       outputs: [archive.lastPathComponent],
                       skipped: [], expected: [], additions: [:], archiveMark: .none, format: format)
    }

    /// Extract plan: `members` nil = whole archive. Existing top-level outputs are refused (no overwrite/merge).
    public func extract(_ archive: URL, members: [String]? = nil, into folder: URL) throws(CoreError) -> ZipPlan {
        try extract(entries: try ZipReader.entries(of: archive), format: .zip, archive: archive, members: members, into: folder)
    }

    /// Same for any format: `entries` come from `ZipReader` (ZIP) or `TarListing` (everything else, listed by the app's runner).
    public func extract(entries: [ZipEntry], format: ArchiveFormat, archive: URL, members: [String]? = nil,
                        into folder: URL) throws(CoreError) -> ZipPlan {


        let chosen = members.map { m in entries.filter { e in m.contains { e.name == $0 || e.name.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } } } ?? entries
        var skipped: [ZipSkipped] = [], ok: [ZipEntry] = []
        for e in chosen {
            if e.isUnsafe { skipped.append(ZipSkipped(name: e.name, reason: .unsafe)) }
            else if e.isEncrypted { skipped.append(ZipSkipped(name: e.name, reason: .encrypted)) }
            else { ok.append(e) }
        }
        if ok.isEmpty { throw .noOp }
        var tops: [String] = []
        for e in ok { let t = String(e.name.split(separator: "/").first ?? ""); if !t.isEmpty, !tops.contains(t) { tops.append(t) } }
        let present = Set((try? FileManager().contentsOfDirectory(atPath: folder.path)) ?? []).map(FileInfo.fold)
        for t in tops where present.contains(FileInfo.fold(t)) { throw .alreadyExists(folder.appendingPathComponent(t).path) }
        let mark = try FileMark.of(archive)
        var nodes: [PlannedNode] = []
        for (g, t) in tops.enumerated() {
            let isDir = ok.contains { $0.name.hasPrefix(t + "/") }
            let bytes = ok.filter { $0.name == t || $0.name.hasPrefix(t + "/") }.reduce(Int64(0)) { $0 + $1.size }
            nodes.append(PlannedNode(source: archive, destination: folder.appendingPathComponent(t), kind: isDir ? .directory : .file,
                                     sourceMark: mark, resolution: .create, bytes: bytes, items: 1, group: g))
        }
        let op = OperationPlan(kind: .zipExtract, policy: .stopOnConflict, destinationFolder: folder, topLevel: nodes,
                               nodes: nodes, strategy: nil)
        return ZipPlan(kind: .extract, operation: op, archive: archive, destination: folder, command: nil,
                       members: ok.map(\.archiveName), outputs: tops, skipped: skipped, expected: [], additions: [:], archiveMark: mark, format: format)
    }

    /// Insert plan: the new archive is built in a temp folder; clashes follow `policy` (skip / replaceAll / keepBoth).
    public func insert(_ files: [URL], into archive: URL, policy: ConflictPolicy) throws(CoreError) -> ZipPlan {
        if let f = ArchiveFormat.detect(archive), f.isReadOnly { throw .unsupportedArchive(archive.path) }   // non-ZIP archives are read-only (ADR 0008)
        guard !files.isEmpty else { throw .noOp }
        guard [.skip, .replaceAll, .keepBoth].contains(policy) else { throw .unsupported(policy.rawValue) }
        let entries = try ZipReader.entries(of: archive)          // ZIP64 / corrupt throw here
        if entries.contains(where: \.isEncrypted) { throw .unsupportedArchive(archive.path) }
        var taken = Set(entries.map { FileInfo.fold(String($0.name.split(separator: "/").first ?? "")) })
        var additions: [String: URL] = [:], order: [String] = [], nodes: [PlannedNode] = []
        let skipped: [ZipSkipped] = []
        var expected = entries.map(\.name)
        for (g, f) in files.enumerated() {
            let info = try FileInfo.read(f)
            var name = f.lastPathComponent
            let clash = taken.contains(FileInfo.fold(name))
            var resolution: Resolution = .create
            if clash {
                switch policy {
                case .skip: resolution = .skip
                case .replaceAll:
                    resolution = .replace(existing: .none)
                    expected.removeAll { $0 == name || $0.hasPrefix(name + "/") }
                default:
                    name = Naming.uniqueName(name, folded: taken); resolution = .rename(to: name)
                }
            }
            nodes.append(PlannedNode(source: f, destination: archive.appendingPathComponent(name), kind: info.kind,
                                     sourceMark: info.mark, resolution: resolution, bytes: info.mark.size, items: 1, group: g))
            if resolution == .skip { continue }
            taken.insert(FileInfo.fold(name)); additions[name] = f; order.append(name)
            expected.append(info.kind == .directory ? name + "/" : name)
            if info.kind == .directory {
                for sub in (try? FileManager().subpathsOfDirectory(atPath: f.path)) ?? [] {
                    let isDir = (try? FileInfo.read(f.appendingPathComponent(sub)))?.kind == .directory
                    expected.append(name + "/" + sub + (isDir ? "/" : ""))
                }
            }
        }
        if additions.isEmpty { throw .noOp }
        let op = OperationPlan(kind: .zipInsert, policy: policy, destinationFolder: archive, topLevel: nodes, nodes: nodes, strategy: nil)
        return ZipPlan(kind: .insert, operation: op, archive: archive, destination: archive.deletingLastPathComponent(),
                       command: nil, members: order, outputs: [], skipped: skipped, expected: expected, additions: additions,
                       archiveMark: try FileMark.of(archive), format: .zip)
    }
}

extension ZipPlan {
    /// Insert step 2: the rebuilt archive must list every expected member before it replaces the original.
    public func verifyInsert(_ rebuilt: URL) throws(CoreError) {
        let names = Set(try ZipReader.entries(of: rebuilt).map(\.name))
        for e in expected where !names.contains(e) { throw .verifyFailed(rebuilt.path) }
    }
}
