import AppKit
import KryCommanderCore

/// Loads/saves `WorkspaceState` as JSON in Application Support (Core never picks platform paths).
@MainActor final class WorkspaceStore {
    let directory: URL
    private var file: URL { directory.appendingPathComponent("workspace.json") }
    private var pending: DispatchWorkItem?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("KryCommander", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func load(home: URL) -> WorkspaceState {
        guard let data = try? Data(contentsOf: file), let s = try? WorkspaceState.restore(from: data, home: home) else {
            return WorkspaceState(home: home)
        }
        return s
    }

    /// Debounced: navigation bursts write once.
    func save(_ make: @escaping @MainActor () -> WorkspaceState) {
        pending?.cancel()
        let w = DispatchWorkItem { [file] in
            MainActor.assumeIsolated { if let d = try? make().encoded() { try? d.write(to: file, options: .atomic) } }
        }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }
}
