import Foundation
import Network
import KryCommanderCore

/// Optional discovery of SMB servers (`_smb._tcp`) with `NWBrowser` (V13-AC-61). Only names are collected; the system
/// resolves them when the user connects. If the local network permission is denied the browser goes to `.waiting` or
/// `.failed` and the list stays empty, nothing else changes.
@MainActor final class BonjourBrowser {
    private var browser: NWBrowser?
    var onChange: (([ServerURL]) -> Void)?
    private(set) var servers: [ServerURL] = []

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            // `<name>.local` is how the system resolves Bonjour names; ServerURL.parse refuses anything odd.
            let found: [ServerURL] = results.compactMap { r in
                guard case let .service(name, _, _, _) = r.endpoint else { return nil }
                let host = name.replacingOccurrences(of: " ", with: "-") + ".local"
                return try? ServerURL.parse("smb://" + host)
            }
            Task { @MainActor in self?.servers = Array(Set(found)).sorted { $0.string < $1.string }; self?.onChange?(self?.servers ?? []) }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.stop() } }
        }
        b.start(queue: .global(qos: .utility))
        browser = b
    }

    func stop() { browser?.cancel(); browser = nil; servers = []; onChange?([]) }
}
