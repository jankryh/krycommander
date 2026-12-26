import Foundation

/// A server kept in the rail. Only the normalized address and a display name; credentials live in the system Keychain.
public struct SavedServer: Sendable, Codable, Equatable, Identifiable {
    public var id: String { server.string }
    public var name: String
    public let server: ServerURL
}

/// Recent and saved servers (`WorkspaceState.network`). Holds no secret by construction: `ServerURL` cannot carry a password.
public struct NetworkState: Sendable, Codable, Equatable {
    public static let recentLimit = 10
    public private(set) var recent: [ServerURL] = []
    public private(set) var saved: [SavedServer] = []
    /// Bonjour discovery of SMB servers (on by default; the system asks for the local network permission).
    public var discovery = true
    public init() {}

    private enum CodingKeys: String, CodingKey { case recent, saved, discovery }
    /// An entry that no longer parses (hand-edited file: password, other scheme) is dropped, not fatal for the whole workspace.
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func lossy<T: Decodable>(_ k: CodingKeys, _: T.Type) throws -> [T] {
            guard var u = try? c.nestedUnkeyedContainer(forKey: k) else { return [] }
            var out: [T] = []
            while !u.isAtEnd { if let v = try? u.decode(T.self) { out.append(v) } else { _ = try? u.decode(Skip.self) } }
            return out
        }
        recent = Array(try lossy(.recent, ServerURL.self).prefix(Self.recentLimit)); saved = try lossy(.saved, SavedServer.self)
        discovery = (try? c.decodeIfPresent(Bool.self, forKey: .discovery)) ?? true
    }
    private struct Skip: Decodable { init(from d: any Decoder) throws {} }

    /// Newest first, deduplicated by normalized URL, at most 10.
    public mutating func visit(_ s: ServerURL) {
        recent.removeAll { $0 == s }; recent.insert(s, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
    }
    public mutating func clearRecent() { recent = [] }

    @discardableResult public mutating func save(_ s: ServerURL, name: String? = nil) -> Bool {
        guard !saved.contains(where: { $0.server == s }) else { return false }
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        saved.append(SavedServer(name: n.isEmpty ? s.display : n, server: s))
        return true
    }
    public mutating func rename(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard let i = saved.firstIndex(where: { $0.id == id }), !n.isEmpty else { return }
        saved[i].name = n
    }
    public mutating func remove(_ id: String) { saved.removeAll { $0.id == id } }
    public mutating func move(from: Int, to: Int) {
        guard saved.indices.contains(from), saved.indices.contains(to) else { return }
        saved.insert(saved.remove(at: from), at: to)
    }
}

/// One attempt to mount a server, as a pure state machine. The app feeds it NetFS callbacks, a timer tick and Cancel;
/// time comes from the caller, so tests never wait. A result that arrives after a timeout or Cancel is never treated as
/// success: it is reported as `lateMount` so the app can offer to open or eject the volume.
public struct MountAttempt: Sendable, Equatable {
    public static let defaultTimeout: TimeInterval = 30
    public enum State: Sendable, Equatable { case idle, running, completed(URL), failed(Int32), timedOut, cancelled }
    public enum Report: Sendable, Equatable { case accepted, ignored, lateMount(URL) }

    public let timeout: TimeInterval
    public private(set) var state = State.idle
    private var started = Date.distantPast
    public init(timeout: TimeInterval = defaultTimeout) { self.timeout = timeout }

    public var isRunning: Bool { state == .running }

    public mutating func start(now: Date) { state = .running; started = now }
    /// Timer: true when this tick ended the attempt.
    @discardableResult public mutating func tick(now: Date) -> Bool {
        guard isRunning, now.timeIntervalSince(started) >= timeout else { return false }
        state = .timedOut; return true
    }
    public mutating func cancel() { if isRunning { state = .cancelled } }

    public mutating func complete(mountPoint: URL) -> Report {
        switch state {
        case .running: state = .completed(mountPoint); return .accepted
        case .timedOut, .cancelled: return .lateMount(mountPoint)
        default: return .ignored
        }
    }
    public mutating func fail(code: Int32) -> Report {
        guard isRunning else { return .ignored }
        state = .failed(code); return .accepted
    }

    /// NetFS reports errno values and a few classic Mac codes (checked on the Mac; anything else is `other`).
    public static func errorKey(code: Int32) -> String {
        switch code {
        case 80, 13, 1, -6600: "network.error.auth"                       // EAUTH, EACCES, EPERM, kNetAuthErrorInternal
        case 2, 50, 51, 64, 65, 68: "network.error.host"                  // ENOENT, ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH (68 = EUSERS on Darwin, a harmless extra)
        case 60, -1001: "network.error.timeout"                           // ETIMEDOUT, NSURLErrorTimedOut
        case -128, 89: "network.error.cancelled"                          // userCanceledErr, ECANCELED
        default: "network.error.other"
        }
    }
    public static let errorKeys = ["network.error.auth", "network.error.host", "network.error.timeout", "network.error.cancelled", "network.error.other"]
}

/// What the app read about one mounted volume (off the main thread).
public struct VolumeFacts: Sendable, Equatable {
    public var name: String, url: URL
    public var isNetwork = false, isInternal = true, isEjectable = false, isBoot = false
    /// Where the system would remount it from (`volumeURLForRemountingKey`), when it is a network volume.
    public var remoteURL: URL?
    public init(name: String, url: URL, isNetwork: Bool = false, isInternal: Bool = true, isEjectable: Bool = false, isBoot: Bool = false, remoteURL: URL? = nil) {
        self.name = name; self.url = url; self.isNetwork = isNetwork; self.isInternal = isInternal
        self.isEjectable = isEjectable; self.isBoot = isBoot; self.remoteURL = remoteURL
    }
    /// Eject only what can really be unmounted: removable media and shares. Never the boot or an internal disk.
    public var canEject: Bool { !isBoot && (isNetwork || isEjectable) }
}

public enum VolumeKind: String, Sendable, CaseIterable { case network, external, local }
public struct VolumeSection: Sendable, Equatable { public let kind: VolumeKind; public let volumes: [VolumeFacts] }

public enum VolumeList {
    /// Network, external, internal (empty groups left out); sorted by name, the boot volume first in its group.
    public static func sections(_ all: [VolumeFacts]) -> [VolumeSection] {
        func kind(_ v: VolumeFacts) -> VolumeKind { v.isNetwork ? .network : v.isInternal && !v.isEjectable ? .local : .external }
        func sorted(_ v: [VolumeFacts]) -> [VolumeFacts] {
            v.sorted {
                if $0.isBoot != $1.isBoot { return $0.isBoot }
                let c = $0.name.localizedCaseInsensitiveCompare($1.name)
                return c == .orderedSame ? $0.url.path < $1.url.path : c == .orderedAscending
            }
        }
        return VolumeKind.allCases.compactMap { k in
            let v = all.filter { kind($0) == k }
            return v.isEmpty ? nil : VolumeSection(kind: k, volumes: sorted(v))
        }
    }

    /// DISKY: local and external disks only. Shares live in the Network section.
    public static func disks(_ all: [VolumeFacts]) -> [VolumeFacts] { all.filter { !$0.isNetwork } }

    /// MÍSTA: saved places minus the mount points of network volumes (a share shows up once, under Network).
    public static func places(_ items: [Place], hidingNetworkIn all: [VolumeFacts]) -> [Place] {
        let net = Set(all.filter(\.isNetwork).map { $0.url.standardizedFileURL.path })
        return items.filter { !net.contains($0.url.standardizedFileURL.path) }
    }

    /// The volume a folder lives on: the longest mount path that is a prefix of the folder.
    public static func containing(_ url: URL, in all: [VolumeFacts]) -> VolumeFacts? {
        let p = url.standardizedFileURL.path
        return all.filter { v in
            let m = v.url.standardizedFileURL.path
            return m == "/" || p == m || p.hasPrefix(m + "/")
        }.max { $0.url.standardizedFileURL.path.count < $1.url.standardizedFileURL.path.count }
    }

    /// The mounted network volume that belongs to a saved or typed server, if any.
    public static func mounted(_ s: ServerURL, in all: [VolumeFacts]) -> VolumeFacts? {
        all.first { $0.isNetwork && s.matches(remount: $0.remoteURL) }
    }
}

extension SavedServer {
    public enum Action: Sendable, Equatable { case mount, openSFTP }
    /// A click in the rail: `sftp` opens a remote pane, everything else goes to the system mounter.
    public var action: Action { server.isMountable ? .mount : .openSFTP }
}
