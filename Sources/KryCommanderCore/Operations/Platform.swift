import Foundation

public protocol Trash: Sendable {          // app: NSWorkspace.recycle; tests: FolderTrash
    func trash(_ urls: [URL]) async throws -> [URL: URL]   // original → trashed location
}
public protocol VolumeResolver: Sendable { func volume(of url: URL) throws -> UInt64 }
public protocol Clock: Sendable { func now() -> Date }
public protocol JournalSink: Sendable {
    func begin(_ plan: OperationPlan) async
    func record(_ planID: UUID, _ effect: Effect) async
    func end(_ outcome: Outcome) async
}

public struct SystemClock: Clock {
    public init() {}
    public func now() -> Date { Date() }
}

/// Volume = device number of the item (works on Linux and macOS).
public struct DeviceVolumeResolver: VolumeResolver {
    public init() {}
    public func volume(of url: URL) throws -> UInt64 {
        try FileInfo.read(url).mark.device
    }
}
