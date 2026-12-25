import Foundation
import KryCommanderCore

/// Runs Core's `ZipCommand`s (ZIP tools and `/usr/bin/tar`) with `Process`: exact argv, never a shell, environment from Core,
/// stdin `/dev/null` (a GUI process cannot answer a passphrase prompt), SIGTERM then SIGKILL after 2 s on cancel or timeout. ADR 0008.
enum ArchiveTool {
    private final class Running: @unchecked Sendable {   // Process is not Sendable; touched only from terminate() and the run closure
        let process = Process()
        func terminate() {
            guard process.isRunning else { return }
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in if process.isRunning { kill(pid, SIGKILL) } }
        }
    }

    /// Returns stdout. A non-zero exit becomes a `CoreError` (tar: `ArchiveCommand.classify`; other tools: `.io` with stderr).
    static func exec(_ c: ZipCommand, timeout: TimeInterval? = nil) async throws -> String {
        let run = Running()
        return try await withTaskCancellationHandler {
            try await Task.detached { () throws -> String in
                let p = run.process
                p.executableURL = URL(fileURLWithPath: c.executable); p.arguments = c.arguments; p.currentDirectoryURL = c.cwd
                if !c.environment.isEmpty { p.environment = ProcessInfo.processInfo.environment.merging(c.environment) { $1 } }
                let out = Pipe(), err = Pipe()
                p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
                try p.run()
                if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { run.terminate() } }
                async let errData = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let stderr = String(decoding: await errData, as: UTF8.self)
                if Task.isCancelled { throw CancellationError() }
                if c.executable == ArchiveCommand.executable {
                    if let e = ArchiveCommand.classify(status: p.terminationStatus, stderr: stderr, archive: c.arguments.first { $0.hasPrefix("/") } ?? "") { throw e }
                } else if p.terminationStatus != 0 {
                    throw CoreError.io(path: c.executable, message: stderr.isEmpty ? "exit \(p.terminationStatus)" : stderr)
                }
                return String(decoding: data, as: UTF8.self)
            }.value
        } onCancel: { run.terminate() }
    }

    static let run: ZipRunner = { c in _ = try await exec(c) }

    /// Extract plan for any format: ZIP reads its central directory, everything else lists with `tar -tv` first.
    @MainActor static func extractPlan(_ archive: URL, members: [String]?, into folder: URL) async throws(CoreError) -> ZipPlan {
        let format = ArchiveFormat.detect(archive) ?? .zip
        if format == .zip { return try ZipPlanner().extract(archive, members: members, into: folder) }
        switch await entries(of: archive) {
        case .success(let (all, _)): return try ZipPlanner().extract(entries: all, format: format, archive: archive, members: members, into: folder)
        case .failure(let e): throw e
        }
    }

    // MARK: listings (cached per archive mark for the session)

    @MainActor private static var cache: [String: [ZipEntry]] = [:]

    /// Entries of a non-ZIP archive from `tar -tvf`. 60 s limit; the caller's task cancellation stops `tar`.
    @MainActor static func entries(of archive: URL) async -> Result<([ZipEntry], Date), CoreError> {
        guard let mark = try? FileMark.of(archive) else { return .failure(.notFound(archive.path)) }
        let key = "\(archive.path)|\(mark.size)|\(mark.modified.timeIntervalSince1970)"
        if let hit = cache[key] { return .success((hit, mark.modified)) }
        do {
            let text = try await exec(ArchiveCommand.list(archive), timeout: ArchiveCommand.listTimeout)
            let year = Calendar.current.component(.year, from: Date())
            let all = try TarListing.parse(text, referenceYear: year, today: Date())
            cache[key] = all
            return .success((all, mark.modified))
        } catch let e as CoreError { return .failure(e) }
        catch is CancellationError { return .failure(.noOp) }
        catch { return .failure(.io(path: archive.path, message: error.localizedDescription)) }
    }
}
