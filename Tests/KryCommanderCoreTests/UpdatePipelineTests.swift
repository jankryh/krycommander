import Testing
import Foundation
@testable import KryCommanderCore

final class FakeSteps: UpdateSteps, @unchecked Sendable {   // lock-guarded test double
    private let lock = NSLock()
    private var log_: [String] = []
    var log: [String] { lock.withLock { log_ } }
    let failAt: String?, failWith: (any Error)?
    var facts = UpdateLogicTests.facts()
    var team: String? = "TEAM1"
    init(failAt: String? = nil, with: (any Error)? = nil) { self.failAt = failAt; failWith = with }
    private func hit(_ s: String) throws {
        lock.withLock { log_.append(s) }
        if s == failAt { throw failWith ?? CocoaError(.fileReadUnknown) }
    }
    func preconditions() async throws { try hit("preconditions") }
    func download() async throws { try hit("download") }
    func verifySignature() async throws { try hit("verifySignature") }
    func attach() async throws -> URL { try hit("attach"); return URL(fileURLWithPath: "/mnt") }
    func readCandidate(mounted: URL) async throws -> BundleFacts { try hit("readCandidate"); return facts }
    func codesignVerify(_ app: URL) async throws { try hit("codesign") }
    func teamID(_ app: URL) async throws -> String? { try hit("teamID"); return team }
    func gatekeeperAssess(_ app: URL) async throws { try hit("gatekeeper") }
    func stage(from app: URL) async throws -> StagedUpdate { try hit("stage"); return StagedUpdate(appURL: URL(fileURLWithPath: "/stage/KryCommander.app")) }
    func verifyStaged(_ s: StagedUpdate) async throws { try hit("verifyStaged") }
    func detach() async { lock.withLock { log_.append("detach") } }
    func removeStaging() async { lock.withLock { log_.append("removeStaging") } }
}

@Suite struct UpdatePipelineTests {
    static let order = ["preconditions", "download", "verifySignature", "attach", "readCandidate", "codesign", "teamID",
                        "gatekeeper", "stage", "verifyStaged"]
    func run(_ f: FakeSteps) async -> Result<StagedUpdate, UpdateRefusal> {
        await UpdatePipeline.run(f, running: UpdateLogicTests.running, releaseVersion: UpdateLogicTests.rel)
    }

    @Test("V12-AC-37 happy path runs the steps in order, detaches, keeps the staging folder")
    func happy() async throws {
        let f = FakeSteps()
        let r = try #require(try? await run(f).get())
        #expect(r.appURL.lastPathComponent == "KryCommander.app")
        #expect(f.log == Self.order + ["detach"])
    }

    @Test("V12-AC-37 failure at each step: specific refusal, nothing later runs, detach iff attached, staging removed")
    func failures() async {
        let expected: [String: UpdateRefusal] = ["preconditions": .notWritable, "download": .download, "verifySignature": .badSignature,
            "attach": .mount, "readCandidate": .badShape, "codesign": .codesign, "teamID": .teamMismatch,
            "gatekeeper": .gatekeeper, "stage": .stage, "verifyStaged": .codesign]
        for (i, step) in Self.order.enumerated() {
            let f = FakeSteps(failAt: step)
            let r = await run(f)
            #expect(r == .failure(expected[step]!), "\(step)")
            let attached = i > Self.order.firstIndex(of: "attach")!
            #expect(f.log == Array(Self.order[...i]) + (attached ? ["detach"] : []) + ["removeStaging"], "\(step): \(f.log)")
        }
    }

    @Test("V12-AC-37 a step's own refusal is kept")
    func ownRefusal() async {
        let f = FakeSteps(failAt: "verifySignature", with: UpdateRefusal.noPublicKey)
        #expect(await run(f) == .failure(.noPublicKey))
    }

    @Test("V12-AC-37 candidate checks run on the facts the steps return, before codesign / spctl")
    func candidateChecks() async {
        let cases: [(BundleFacts?, String?, UpdateRefusal, String)] = [
            (UpdateLogicTests.facts(id: "x.y"), nil, .bundleMismatch, "readCandidate"),
            (UpdateLogicTests.facts(v: "1.0.0", b: "9"), nil, .versionMismatch, "readCandidate"),
            (UpdateLogicTests.facts(b: "1"), nil, .notNewer, "readCandidate"),
            (nil, "OTHER", .teamMismatch, "teamID"),
            (nil, nil, .teamMismatch, "teamID")]
        for (facts, team, refusal, last) in cases {
            let f = FakeSteps()
            if let facts { f.facts = facts }
            if facts == nil { f.team = team }
            #expect(await run(f) == .failure(refusal))
            #expect(f.log.last == "removeStaging" && f.log.contains("detach") && !f.log.contains("gatekeeper") && !f.log.contains("stage"), "\(refusal): \(f.log)")
            #expect(f.log.contains(last))
            if last == "readCandidate" { #expect(!f.log.contains("codesign")) }
        }
    }

    @Test("V12-AC-37 signature is verified before the DMG is mounted")
    func signatureBeforeMount() {
        let o = Self.order
        #expect(o.firstIndex(of: "verifySignature")! < o.firstIndex(of: "attach")!)
    }
}

@Suite struct UpdateHelperTests {
    func sh(_ dir: TempDir, pid: Int32, verifier: String, staged: String = "staged", timeout: Int = 5) throws -> Int32 {
        let script = dir.path("helper.sh")
        try UpdateHelperScript.source.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, String(pid), dir.path("target").path, dir.path(staged).path, dir.path("backup").path,
                       verifier, String(timeout), "/usr/bin/true"]
        try p.run(); p.waitUntilExit()
        return p.terminationStatus
    }
    func deadPID() throws -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/true"); try p.run(); p.waitUntilExit()
        return p.processIdentifier
    }
    func tree() throws -> TempDir {
        try TempDir.make(["target/v": .file("old"), "staged/v": .file("new")])
    }

    @Test("V12-AC-41 successful swap: new app at target, backup gone")
    func swap() throws {
        let d = try tree()
        #expect(try sh(d, pid: deadPID(), verifier: "/usr/bin/true") == 0)
        #expect(d.read("target/v") == "new" && !d.exists("backup") && !d.exists("staged"))
    }

    @Test("V12-AC-41 failing verification restores the original")
    func rollback() throws {
        let d = try tree()
        #expect(try sh(d, pid: deadPID(), verifier: "/usr/bin/false") == 5)
        #expect(d.read("target/v") == "old" && !d.exists("backup"))
    }

    @Test("V12-AC-41 missing staged app leaves the original alone")
    func missingStaged() throws {
        let d = try tree()
        #expect(try sh(d, pid: deadPID(), verifier: "/usr/bin/true", staged: "nope") == 3)
        #expect(d.read("target/v") == "old" && !d.exists("backup"))
    }

    @Test("V12-AC-41 parent that never exits: nothing touched")
    func timeout() throws {
        let d = try tree()
        #expect(try sh(d, pid: getpid(), verifier: "/usr/bin/true", timeout: 1) == 2)
        #expect(d.read("target/v") == "old" && d.read("staged/v") == "new" && !d.exists("backup"))
    }

    @Test("V12-AC-41 paths with spaces and shell characters are not interpreted")
    func hostilePaths() throws {
        let d = try TempDir.make(["t $(touch pwned)/v": .file("old"), "s;x/v": .file("new")])
        let script = d.path("h.sh")
        try UpdateHelperScript.source.write(to: script, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, String(try deadPID()), d.path("t $(touch pwned)").path, d.path("s;x").path, d.path("b `x`").path,
                       "/usr/bin/true", "5", "/usr/bin/true"]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0 && d.read("t $(touch pwned)/v") == "new" && !d.exists("pwned"))
    }
}
