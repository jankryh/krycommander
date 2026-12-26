import AppKit
import KryCommanderCore

/// Browse state of a pane that shows the inside of a ZIP as a virtual folder (M2-AC-18). All listing is Core (`ZipReader`, `ZipBrowser`).
struct ZipView {
    let archive: URL
    var prefix: String = ""        // "" or "dir/sub/"
    var format: ArchiveFormat { ArchiveFormat.detect(archive) ?? .zip }
    var listing: Task<Void, Never>?   // running `tar -tv`: cancelled when the pane leaves the archive
}

/// File promise for dragging a member out to Finder or the other pane (M2-AC-28): extracts through Core's planner/executor
/// into a temp folder (unsafe members excluded) and moves the result to the promised URL.
final class ZipPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, Sendable {
    let archive: URL, member: String
    private static let queue = OperationQueue()
    init(archive: URL, member: String) { self.archive = archive; self.member = member }

    private var trimmed: String { member.hasSuffix("/") ? String(member.dropLast()) : member }
    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String { (trimmed as NSString).lastPathComponent }
    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { Self.queue }   // never the main thread

    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        let box = ErrorBox(), sem = DispatchSemaphore(value: 0)
        let archive = archive, member = member, name = trimmed
        Task.detached {
            do {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("krycommander-drag-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                let plan = try await ArchiveTool.extractPlan(archive, members: [member], into: tmp)
                let out = await OperationsController.runTemp(plan)
                if let e = out.error { throw e }
                try FileManager.default.moveItem(at: tmp.appendingPathComponent(name), to: url)
            } catch { box.error = error }
            sem.signal()
        }
        sem.wait()                       // runs on the promise queue, so blocking is fine
        completionHandler(box.error)
    }
}
final class ErrorBox: @unchecked Sendable { var error: (any Error)? }   // written before sem.signal(), read after sem.wait()

extension PaneViewController {
    func enterZip(_ archive: URL) {
        zip = ZipView(archive: archive)
        state.enter(state.folder); table.reloadData(); reloadZip(); onTabsChanged?()
    }

    func leaveZip(focus name: String?) { zip?.listing?.cancel(); zip = nil; state.enter(state.folder); table.reloadData(); reload(focus: name); onTabsChanged?() }

    func reloadZip() {
        guard let z = zip else { return }
        loadGeneration += 1
        let gen = loadGeneration, prep = prepareInput
        z.listing?.cancel()
        let task = Task { [weak self] in
            let result: Result<([ZipEntry], Date), CoreError>
            if z.format == .zip {
                result = await Task.detached { () -> Result<([ZipEntry], Date), CoreError> in
                    do throws(CoreError) {
                        let all = try ZipReader.entries(of: z.archive)
                        return .success((all, (try? FileMark.of(z.archive))?.modified ?? Date()))
                    } catch { return .failure(error) }
                }.value
            } else {
                result = await ArchiveTool.entries(of: z.archive)      // `tar -tv`: off the main thread, 60 s limit, cancellable, cached
            }
            guard let self, gen == self.loadGeneration, !Task.isCancelled else { return }
            switch result {
            case .success(let (all, modified)):
                let listed = await Task.detached { prep.prepare(ZipBrowser.entries(all, in: z.prefix, archive: z.archive, modified: modified)) }.value
                guard gen == self.loadGeneration, !Task.isCancelled, let prepared = await self.current(listed, gen: gen), !Task.isCancelled else { return }
                self.state.load(prepared)
                self.table.reloadData(); self.syncTableCursorPublic(); self.updateChrome()
            case .failure(let e):                 // ZIP64 / corrupt / encrypted: say so, go back to the real folder
                self.onError?(e); self.leaveZip(focus: z.archive.lastPathComponent)
            }
        }
        zip?.listing = task
    }

    /// Return / double click inside a browsed ZIP: folders navigate, `..` goes up, files are extracted to a temp folder and opened.
    func zipActivate() {
        guard let z = zip else { return }
        if state.isOnParentRow { zipUp(); return }
        guard let e = state.cursorEntry else { return }
        if e.kind == .directory {
            zip?.prefix = ZipBrowser.member(of: e, archive: z.archive)
            state.enter(state.folder); table.reloadData(); reloadZip()
        } else { onZipOpen?(z.archive, ZipBrowser.member(of: e, archive: z.archive)) }
    }

    func zipUp() {
        guard let z = zip else { return }
        if z.prefix.isEmpty { leaveZip(focus: z.archive.lastPathComponent); return }
        let parts = z.prefix.split(separator: "/").dropLast()
        zip?.prefix = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
        state.enter(state.folder); table.reloadData(); reloadZip()
    }

    /// Members under the cursor / marks as archive member paths.
    func zipMemberTargets() -> [String] {
        guard let z = zip else { return [] }
        return state.targets.map { ZipBrowser.member(of: $0, archive: z.archive) }
    }

    func zipPromise(for row: Int) -> (any NSPasteboardWriting)? {
        guard let z = zip, row < state.visible.count, state.visible[row].name != PaneState.parentRowName else { return nil }
        let d = ZipPromiseDelegate(archive: z.archive, member: ZipBrowser.member(of: state.visible[row], archive: z.archive))
        promiseDelegates.append(d)       // the provider keeps only a weak reference
        return NSFilePromiseProvider(fileType: "public.data", delegate: d)
    }
}
