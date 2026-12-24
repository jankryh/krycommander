import AppKit
import NetFS
import KryCommanderCore

/// NetFS glue for one mount at a time (V13-AC-57, 58). Every decision (timeout, cancel, late result, error text) is Core's
/// `MountAttempt`; this only feeds it NetFS callbacks and a 0.5 s tick. NetFS shows the system credential dialog and
/// offers the Keychain itself: the app passes no user name or password and never sees one.
@MainActor final class NetworkMounter {
    enum Result { case mounted(URL), failed(key: String), timedOut, cancelled, late(URL) }

    private(set) var attempt = MountAttempt()
    private var request: AsyncRequestID?
    private var timer: Timer?
    private var done: ((Result) -> Void)?
    var isBusy: Bool { attempt.isRunning }

    /// `done` runs on the main thread. After a timeout or Cancel it may run once more with `.late` if the mount still completes.
    func mount(_ server: ServerURL, done: @escaping (Result) -> Void) {
        guard !attempt.isRunning else { return }
        attempt = MountAttempt(); attempt.start(now: Date()); self.done = done
        let open = NSMutableDictionary(dictionary: [kNAUIOptionKey as String: kNAUIOptionAllowUI as String])
        var id: AsyncRequestID?
        let rc = NetFSMountURLAsync(server.url as CFURL, nil, nil, nil, open, nil, &id, DispatchQueue.main) { [weak self] status, _, points in
            let mountPoint = (points as? [String])?.first
            MainActor.assumeIsolated { self?.reported(status: status, mountPoint: mountPoint) }
        }
        request = id
        if rc != 0 { _ = attempt.fail(code: rc); stopTimer(); done(.failed(key: MountAttempt.errorKey(code: rc))); return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.attempt.tick(now: Date()) else { return }
                self.stopRequest(); self.done?(.timedOut)
            }
        }
    }

    func cancel() {
        guard attempt.isRunning else { return }
        attempt.cancel(); stopRequest(); done?(.cancelled)
    }

    private func reported(status: Int32, mountPoint: String?) {
        if status == 0, let mountPoint {
            let url = URL(fileURLWithPath: mountPoint, isDirectory: true)
            switch attempt.complete(mountPoint: url) {
            case .accepted: stopTimer(); done?(.mounted(url))
            case .lateMount(let u): done?(.late(u))
            case .ignored: break
            }
        } else if attempt.fail(code: status == 0 ? -1 : status) == .accepted {
            stopTimer(); done?(.failed(key: MountAttempt.errorKey(code: status)))
        }
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }
    private func stopRequest() { stopTimer(); if let r = request { NetFSMountURLCancel(r) }; request = nil }
}

/// Unmount through NSWorkspace on a background queue: a stalled share must not block the main thread.
enum VolumeEjector {
    static func eject(_ url: URL, done: @escaping @Sendable (Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: url); done(nil) } catch { done(error) }
        }
    }
}
