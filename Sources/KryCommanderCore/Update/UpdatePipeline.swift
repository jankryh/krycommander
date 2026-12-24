import Foundation

public struct StagedUpdate: Sendable, Equatable {
    public let appURL: URL
    public init(appURL: URL) { self.appURL = appURL }
}

/// The effects of an update, supplied by the app. A throwing step stops the pipeline; throw `UpdateRefusal` for a
/// specific reason, any other error becomes the step's default refusal.
public protocol UpdateSteps: Sendable {
    func preconditions() async throws
    func download() async throws
    func verifySignature() async throws
    func attach() async throws -> URL
    func readCandidate(mounted: URL) async throws -> BundleFacts
    func codesignVerify(_ app: URL) async throws
    func teamID(_ app: URL) async throws -> String?
    func gatekeeperAssess(_ app: URL) async throws
    func stage(from app: URL) async throws -> StagedUpdate
    func verifyStaged(_ s: StagedUpdate) async throws
    func detach() async
    func removeStaging() async
}

public enum UpdatePipeline {
    /// Runs the checks in the order of ADR 0006. The first failure wins; later steps never run.
    /// `detach` runs after a successful `attach`; `removeStaging` after any failure.
    public static func run(_ s: some UpdateSteps, running: BundleFacts, releaseVersion: AppVersion) async -> Result<StagedUpdate, UpdateRefusal> {
        var attached = false
        func step<T>(_ fallback: UpdateRefusal, _ body: () async throws -> T) async throws -> T {
            do { return try await body() } catch let r as UpdateRefusal { throw r } catch { throw fallback }
        }
        func fail(_ r: UpdateRefusal) async -> Result<StagedUpdate, UpdateRefusal> {
            if attached { await s.detach() }
            await s.removeStaging()
            return .failure(r)
        }
        do {
            try await step(.notWritable) { try await s.preconditions() }
            try await step(.download) { try await s.download() }
            try await step(.badSignature) { try await s.verifySignature() }
            let mount = try await step(.mount) { try await s.attach() }
            attached = true
            var facts = try await step(.badShape) { try await s.readCandidate(mounted: mount) }
            let app = mount.appendingPathComponent("KryCommander.app")
            if let r = UpdateCandidate.validateIdentity(running: running, candidate: facts, releaseVersion: releaseVersion) { throw r }
            try await step(.codesign) { try await s.codesignVerify(app) }
            facts.teamID = try await step(.teamMismatch) { try await s.teamID(app) }
            if let r = UpdateCandidate.validateTeam(running: running, candidate: facts) { throw r }
            try await step(.gatekeeper) { try await s.gatekeeperAssess(app) }
            let staged = try await step(.stage) { try await s.stage(from: app) }
            try await step(.codesign) { try await s.verifyStaged(staged) }
            await s.detach(); attached = false
            return .success(staged)
        } catch {
            return await fail(error as? UpdateRefusal ?? .stage)
        }
    }
}
