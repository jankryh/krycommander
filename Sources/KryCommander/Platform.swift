import AppKit
import KryCommanderCore
@preconcurrency import QuickLookUI

// Platform adapters behind Core protocols. No decisions here.

/// `Trash` via NSWorkspace.recycle; returns original → trashed URL. Never deletes permanently.
struct WorkspaceTrash: Trash {
    @MainActor private func recycle(_ urls: [URL]) async throws -> [URL: URL] {
        try await withCheckedThrowingContinuation { c in
            NSWorkspace.shared.recycle(urls) { map, error in
                if let error { c.resume(throwing: error) } else { c.resume(returning: map) }
            }
        }
    }
    func trash(_ urls: [URL]) async throws -> [URL: URL] { try await recycle(urls) }
}

/// Watches one folder with a vnode DispatchSource; calls `onChange` (main queue, debounced 0.3 s).
@MainActor final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    func watch(_ folder: URL, onChange: @escaping @MainActor () -> Void) {
        stop()
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend],
                                                          queue: .main)
        s.setEventHandler { [weak self] in
            self?.pending?.cancel()
            let w = DispatchWorkItem { MainActor.assumeIsolated { onChange() } }
            self?.pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }
    func stop() { source?.cancel(); source = nil; pending?.cancel() }
}

/// Open / Open With / packages.
@MainActor enum Launchers {
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    static func openWithMenu(for url: URL, target: AnyObject, action: Selector) -> NSMenu {
        let menu = NSMenu()
        let ws = NSWorkspace.shared
        let def = ws.urlForApplication(toOpen: url)
        var apps = ws.urlsForApplications(toOpen: url)
        if let def { apps.removeAll { $0 == def }; apps.insert(def, at: 0) }
        for app in apps {
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let item = NSMenuItem(title: app == def ? L("openWith.default", name) : name, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = [url, app]
            item.image = ws.icon(forFile: app.path)
            menu.addItem(item)
        }
        return menu
    }

    static func open(_ url: URL, with app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Whether the volume holding `url` can clone files (APFS). mac_risk: `volumeSupportsFileCloningKey` written from memory;
/// any failure reads as "no", which only means a normal copy.
@Sendable func volumeSupportsFileCloning(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning == true
}
