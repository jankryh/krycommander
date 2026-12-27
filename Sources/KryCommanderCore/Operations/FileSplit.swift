import Foundation

/// Part size presets of Split File (decimal-free: binary units, FAT32 = 4 GiB − 1 B).
public enum SplitPreset: CaseIterable, Sendable {
    case mb100, mb650, mb700, fat32
    public var bytes: Int64 {
        switch self {
        case .mb100: 100 << 20
        case .mb650: 650 << 20
        case .mb700: 700 << 20
        case .fat32: (4 << 30) - 1
        }
    }
    public var localizationKey: String { "split.preset.\(self)" }

    /// `500`, `500k`, `1.5 MB`, `2g` (binary units); nil when it is not a positive size.
    public static func parse(_ text: String) -> Int64? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "ib", with: "").replacingOccurrences(of: "b", with: "")
        guard let last = t.last else { return nil }
        let factor: Double = switch last { case "k": 1_024; case "m": 1_048_576; case "g": 1_073_741_824; default: 1 }
        let number = factor == 1 && !"kmg".contains(last) ? t : String(t.dropLast())
        guard let n = Double(number.trimmingCharacters(in: .whitespaces)), n > 0, n * factor < 1e15 else { return nil }
        return Int64(n * factor)
    }
}

public struct SplitPart: Sendable, Equatable { public let url: URL, size: Int64 }

/// A reviewed split: the parts and the checksum file it will create next to them.
public struct SplitPlan: Sendable {
    public let operation: OperationPlan
    public let source: URL, sourceMark: FileMark, partSize: Int64
    public let parts: [SplitPart]
    public let checksum: URL
    /// Output names that already exist; the review refuses to confirm while there are any (never overwritten).
    public let conflicts: [String]
    public var totalBytes: Int64 { sourceMark.size }
}

public enum FileSplit {
    public static let minPartSize: Int64 = 64 << 10
    public static let maxParts = 999

    public static func partName(_ base: String, _ index: Int) -> String { base + "." + String(format: "%03d", index) }

    public static func plan(source: URL, size: Int64, partSize: Int64, destination: URL, mark: FileMark? = nil,
                            exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) || (try? $0.checkResourceIsReachable()) == true }) throws(CoreError) -> SplitPlan {
        guard partSize >= minPartSize, size > partSize, (size + partSize - 1) / partSize <= Int64(maxParts) else { throw .invalidSplit(source.lastPathComponent) }
        let name = source.lastPathComponent
        var parts: [SplitPart] = [], left = size, i = 1
        while left > 0 {
            let n = min(left, partSize)
            parts.append(SplitPart(url: destination.appendingPathComponent(partName(name, i)), size: n)); left -= n; i += 1
        }
        let sums = destination.appendingPathComponent(name + ".sha256")
        let conflicts = (parts.map(\.url) + [sums]).filter(exists).map(\.lastPathComponent)
        let m = mark ?? FileMark(device: 0, inode: 0, size: size, modified: Date(timeIntervalSince1970: 0))
        let node = PlannedNode(source: source, destination: destination, kind: .file, sourceMark: m, resolution: .create, bytes: size, items: parts.count + 1, group: 0)
        let op = OperationPlan(kind: .split, policy: .stopOnConflict, destinationFolder: destination, topLevel: [node], nodes: [node], strategy: nil)
        return SplitPlan(operation: op, source: source, sourceMark: m, partSize: partSize, parts: parts, checksum: sums, conflicts: conflicts)
    }

    /// Reads the source once (hashing while it cuts), writes each part with an exclusive create and journals it as it finishes.
    /// Cancel: the half-written part goes to the Trash (not journaled), finished parts stay journaled, no checksum file is written.
    public static func run(_ plan: SplitPlan, provider: any DigestProvider, trash: any Trash, journal: (any JournalSink)?,
                           chunkSize: Int = Checksum.chunkSize, shouldStop: () -> Bool = { Task.isCancelled },
                           progress: (OperationProgress) -> Void = { _ in }) async -> Outcome {
        let id = plan.operation.id
        await journal?.begin(plan.operation)
        var created: [URL] = [], partial: [URL] = []
        func finish(_ status: Outcome.Status, _ error: CoreError? = nil) async -> Outcome {
            let o = Outcome(planID: id, status: status, created: created, partial: partial, error: error)
            await journal?.end(o); return o
        }
        guard plan.conflicts.isEmpty else { return await finish(.failed, .alreadyExists(plan.conflicts[0])) }
        guard plan.sourceMark.inode == 0 || (try? FileMark.of(plan.source)) == plan.sourceMark else { return await finish(.failed, .changedSinceReview(plan.source.path)) }
        var hasher: any DigestHasher
        let input: FileHandle
        do { hasher = try provider.hasher(.sha256); input = try FileHandle(forReadingFrom: plan.source) } catch let e as CoreError { return await finish(.failed, e) }
        catch { return await finish(.failed, .io(path: plan.source.path, message: error.localizedDescription)) }
        defer { try? input.close() }
        var prog = OperationProgress(totalItems: plan.parts.count + 1, totalBytes: plan.totalBytes, started: Date())
        progress(prog)

        for part in plan.parts {
            if shouldStop() { return await finish(.cancelled) }
            let fd = open(part.url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard fd >= 0 else { return await finish(.failed, errno == EEXIST ? .alreadyExists(part.url.path) : .io(path: part.url.path, message: String(cString: strerror(errno)))) }
            let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var written: Int64 = 0
            do {
                while written < part.size {
                    if shouldStop() {
                        try? out.close(); _ = try? await trash.trash([part.url]); partial.append(part.url)
                        return await finish(.cancelled)
                    }
                    guard let chunk = try input.read(upToCount: Int(min(Int64(chunkSize), part.size - written))), !chunk.isEmpty else { throw CoreError.changedSinceReview(plan.source.path) }
                    chunk.withUnsafeBytes { hasher.update($0) }
                    try out.write(contentsOf: chunk)
                    written += Int64(chunk.count); prog.doneBytes += Int64(chunk.count); progress(prog)
                }
                try out.close()
            } catch {
                try? out.close(); _ = try? await trash.trash([part.url]); partial.append(part.url)
                return await finish(.failed, (error as? CoreError) ?? .io(path: part.url.path, message: error.localizedDescription))
            }
            created.append(part.url)
            await journal?.record(id, .created(part.url, (try? FileMark.of(part.url)) ?? .none))
            prog.doneItems += 1; progress(prog)
        }
        // the source must not have changed while it was read, or the digest would describe something else
        if plan.sourceMark.inode != 0, (try? FileMark.of(plan.source)) != plan.sourceMark { return await finish(.failed, .changedSinceReview(plan.source.path)) }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let text = ChecksumFile.render([(plan.source.lastPathComponent, hex)], algorithm: .sha256)
        let sfd = open(plan.checksum.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard sfd >= 0 else { return await finish(.failed, errno == EEXIST ? .alreadyExists(plan.checksum.path) : .io(path: plan.checksum.path, message: String(cString: strerror(errno)))) }
        let sh = FileHandle(fileDescriptor: sfd, closeOnDealloc: true)
        do { try sh.write(contentsOf: Data(text.utf8)); try sh.close() }
        catch { try? sh.close(); _ = try? await trash.trash([plan.checksum]); partial.append(plan.checksum); return await finish(.failed, .io(path: plan.checksum.path, message: error.localizedDescription)) }
        created.append(plan.checksum)
        await journal?.record(id, .created(plan.checksum, (try? FileMark.of(plan.checksum)) ?? .none))
        prog.doneItems += 1; progress(prog)
        return await finish(.completed)
    }
}

public enum JoinVerdict: Sendable, Equatable { case verified, mismatch, notVerified, sumsUnusable }

#if !canImport(Darwin)
/// glibc's renameat2 (>= 2.28) is not in the Swift Glibc module map.
@_silgen_name("renameat2") private func kc_renameat2(_ o: Int32, _ from: UnsafePointer<CChar>, _ n: Int32, _ to: UnsafePointer<CChar>, _ flags: UInt32) -> Int32
#endif

public struct JoinPlan: Sendable {
    public let operation: OperationPlan
    public let parts: [URL], marks: [FileMark]
    public let output: URL
    /// The name the sums file lists (the output name before keep-both naming).
    public let originalName: String
    public let sums: URL?
    public var totalBytes: Int64 { marks.reduce(0) { $0 + $1.size } }
}

public struct JoinResult: Sendable { public let outcome: Outcome, verdict: JoinVerdict? }

public enum FileJoin {
    /// `a.zip.001` → `.002` … up to the first gap. A chosen file that is not `.001`, a single part or a hole after the gap → `invalidJoin`.
    public static func discover(_ first: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) throws(CoreError) -> [URL] {
        let name = first.lastPathComponent
        guard name.count > 4, name.hasSuffix(".001") else { throw .invalidJoin(name) }
        let base = String(name.dropLast(4)), folder = first.deletingLastPathComponent()
        var parts = [first], n = 2
        while n <= FileSplit.maxParts, exists(folder.appendingPathComponent(FileSplit.partName(base, n))) { parts.append(folder.appendingPathComponent(FileSplit.partName(base, n))); n += 1 }
        guard parts.count > 1 else { throw .invalidJoin(name) }
        if n < FileSplit.maxParts, ((n + 1)...FileSplit.maxParts).contains(where: { exists(folder.appendingPathComponent(FileSplit.partName(base, $0))) }) { throw .invalidJoin(FileSplit.partName(base, n)) }
        return parts
    }

    public static func plan(first: URL, destination: URL, existing: Set<String>, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) throws(CoreError) -> JoinPlan {
        let parts = try discover(first, exists: exists)
        // a symlink part: the mark would describe the link, the bytes come from its target (V16-AC-14)
        for u in parts { var st = stat(); guard lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw .invalidJoin(u.lastPathComponent) } }
        let marks = try parts.map { (u: URL) throws(CoreError) -> FileMark in try FileMark.of(u) }
        let original = String(first.lastPathComponent.dropLast(4))
        let out = destination.appendingPathComponent(Naming.uniqueName(original, existing: existing))
        let sumsURL = first.deletingLastPathComponent().appendingPathComponent(original + ".sha256")
        let node = PlannedNode(source: first, destination: out, kind: .file, sourceMark: marks[0], resolution: .create, bytes: marks.reduce(0) { $0 + $1.size }, items: 1, group: 0)
        let op = OperationPlan(kind: .join, policy: .keepBoth, destinationFolder: destination, topLevel: [node], nodes: [node], strategy: nil)
        return JoinPlan(operation: op, parts: parts, marks: marks, output: out, originalName: original, sums: exists(sumsURL) ? sumsURL : nil)
    }

    /// Concatenates the parts into a hidden staging file next to the output, hashing while it writes, compares with the `.sha256`
    /// file, and only then links the staging file to its final name (create-exclusive, never an overwrite). A mismatch publishes nothing.
    public static func run(_ plan: JoinPlan, provider: any DigestProvider, trash: any Trash, journal: (any JournalSink)?,
                           chunkSize: Int = Checksum.chunkSize, shouldStop: () -> Bool = { Task.isCancelled },
                           publish: Publish = .system, progress: (OperationProgress) -> Void = { _ in }) async -> JoinResult {
        let id = plan.operation.id
        await journal?.begin(plan.operation)
        func finish(_ status: Outcome.Status, _ error: CoreError? = nil, created: [URL] = [], partial: [URL] = [], verdict: JoinVerdict? = nil) async -> JoinResult {
            let o = Outcome(planID: id, status: status, created: created, partial: partial, error: error)
            await journal?.end(o); return JoinResult(outcome: o, verdict: verdict)
        }
        for (u, m) in zip(plan.parts, plan.marks) where (try? FileMark.of(u)) != m { return await finish(.failed, .changedSinceReview(u.path)) }
        var expected: String?, sumsUnusable = false
        if let sums = plan.sums {
            // a sums file is a few lines: read at most 1 MiB of it
            if let h = try? FileHandle(forReadingFrom: sums), let data = try? h.read(upToCount: 1 << 20), let text = String(data: data, encoding: .utf8) {
                expected = ChecksumFile.parse(text, fileName: sums.lastPathComponent).entries.first { $0.path == plan.originalName && !$0.unsafe }?.hex.lowercased()
            }
            sumsUnusable = expected == nil
        }
        let staging = plan.output.deletingLastPathComponent().appendingPathComponent(".kcjoin-\(UUID().uuidString)")
        var hasher: any DigestHasher
        do { hasher = try provider.hasher(.sha256) } catch { return await finish(.failed, error) }
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return await finish(.failed, .io(path: staging.path, message: String(cString: strerror(errno)))) }
        let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var prog = OperationProgress(totalItems: 1, totalBytes: plan.totalBytes, started: Date())
        progress(prog)
        func discard(_ status: Outcome.Status, _ error: CoreError?) async -> JoinResult {
            try? out.close(); _ = try? await trash.trash([staging]); return await finish(status, error, partial: [staging])
        }
        do {
            for (u, mark) in zip(plan.parts, plan.marks) {
                let input = try FileHandle(forReadingFrom: u); defer { try? input.close() }
                var read: Int64 = 0
                while true {
                    if shouldStop() { return await discard(.cancelled, nil) }
                    guard let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                    chunk.withUnsafeBytes { hasher.update($0) }
                    try out.write(contentsOf: chunk)
                    read += Int64(chunk.count); prog.doneBytes += Int64(chunk.count); progress(prog)
                }
                // re-check after the read, with or without a .sha256: a part that changed mid-join publishes nothing (V16-AC-13)
                if read != mark.size || (try? FileMark.of(u)) != mark { throw CoreError.changedSinceReview(u.path) }
            }
            try out.close()
        } catch { return await discard(.failed, (error as? CoreError) ?? .io(path: plan.output.path, message: error.localizedDescription)) }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let verdict: JoinVerdict = expected == nil ? (sumsUnusable ? .sumsUnusable : .notVerified) : (expected == hex ? .verified : .mismatch)
        if verdict == .mismatch { return await discard(.failed, .verifyFailed(plan.originalName)).withVerdict(.mismatch) }
        let rc = publish.run(staging.path, plan.output.path)
        guard rc == 0 else {
            let e: CoreError = rc == EEXIST ? .alreadyExists(plan.output.path) : (rc == ENOTSUP ? .publishUnsupported(plan.output.path) : .io(path: plan.output.path, message: String(cString: strerror(rc))))
            return await discard(.failed, e)
        }
        unlink(staging.path)   // after a rename the staging name is already gone; harmless
        await journal?.record(id, .created(plan.output, (try? FileMark.of(plan.output)) ?? .none))
        prog.doneItems = 1; progress(prog)
        return await finish(.completed, created: [plan.output], verdict: verdict)
    }

    /// Create-exclusive publish of the staging file (never an overwrite). Each step returns 0 or an errno.
    public struct Publish: Sendable {
        public var link: @Sendable (String, String) -> Int32
        public var renameExclusive: @Sendable (String, String) -> Int32
        public init(link: @escaping @Sendable (String, String) -> Int32, renameExclusive: @escaping @Sendable (String, String) -> Int32) { self.link = link; self.renameExclusive = renameExclusive }

        public static let system = Publish(
            link: { Foundation.link($0, $1) == 0 ? 0 : errno },
            renameExclusive: { from, to in
                #if canImport(Darwin)
                return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                #else
                return kc_renameat2(AT_FDCWD, from, AT_FDCWD, to, 1 /* RENAME_NOREPLACE */) == 0 ? 0 : errno
                #endif
            })

        /// Hard link first (FAT32, exFAT, smbfs and FUSE mounts refuse it), then an exclusive rename; ENOTSUP when neither works.
        func run(_ from: String, _ to: String) -> Int32 {
            let l = link(from, to)
            guard [EPERM, ENOTSUP, EOPNOTSUPP, EXDEV, EMLINK, ENOSYS].contains(l) else { return l }
            let r = renameExclusive(from, to)
            return [EPERM, ENOTSUP, EOPNOTSUPP, EXDEV, ENOSYS, EINVAL].contains(r) ? ENOTSUP : r
        }
    }
}

extension JoinResult { fileprivate func withVerdict(_ v: JoinVerdict) -> JoinResult { JoinResult(outcome: outcome, verdict: v) } }

extension Job {
    /// Split through the one queue (ADR 0007); a cancelled job leaves no partial part behind.
    public static func split(_ plan: SplitPlan, title: String, provider: any DigestProvider, trash: any Trash, journal: (any JournalSink)?) -> Job {
        Job(title: title) { gate, progress in
            gate.waitIfPaused()
            return await FileSplit.run(plan, provider: provider, trash: trash, journal: journal, progress: progress)
        }
    }

    /// Join through the queue; `report` receives the verification result for the window.
    public static func join(_ plan: JoinPlan, title: String, provider: any DigestProvider, trash: any Trash, journal: (any JournalSink)?,
                            report: @escaping @Sendable (JoinVerdict?) -> Void) -> Job {
        Job(title: title) { gate, progress in
            gate.waitIfPaused()
            let r = await FileJoin.run(plan, provider: provider, trash: trash, journal: journal, progress: progress)
            report(r.verdict)
            return r.outcome
        }
    }
}
