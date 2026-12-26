import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15CarryoverBTests {
    @Test("m3 deleting a folder that holds a FIFO says unsupported, not unaddressable")
    func fifoInFolder() async throws {
        let fake = FakeRemote(); fake.dirs.insert("/srv/d")
        fake.listingText["/srv/d"] = "prw-r--r--    ? 1000 1000 0 Dec 25 18:36 /srv/d/fifo\n"
        let login = try RemotePath("/home/jan")
        let t = RemoteTarget(path: try RemotePath("/srv/d"), kind: .directory, size: 0, modified: Date(), safety: .ok)
        await #expect(throws: CoreError.unsupported("fifo")) {
            _ = try await RemotePlanner.delete([t], server: V15SessionTests.srv, login: login, lister: fake)
        }
        let sp = RemoteTarget(path: try RemotePath("/srv/p"), kind: .file, size: 0, modified: Date(), safety: .special)
        await #expect(throws: CoreError.unsupported("p")) {
            _ = try await RemotePlanner.delete([sp], server: V15SessionTests.srv, login: login, lister: fake)
        }
    }

    @Test("ssh -G that times out is a timeout, not a host-key question")
    func resolveTimeout() async {
        let run = ScriptedRunner { spec in
            spec.arguments.first == "-G" ? ProcessResult(status: -1, timedOut: true) : ProcessResult(status: 255, stderr: "Host key verification failed.\n")
        }
        let s = SFTPSession(server: V15SessionTests.srv, directory: V15SessionTests.dir, runner: run)
        guard case .failed(.timedOut) = await s.connect() else { Issue.record("expected timedOut"); return }
    }

    @Test("m4 a failing ssh -G passes its stderr through classify instead of a host-key question")
    func brokenConfig() async {
        let run = ScriptedRunner { spec in
            spec.arguments.first == "-G" ? ProcessResult(status: 255, stderr: "/home/u/.ssh/config line 3: Bad configuration option: foo\n")
                : ProcessResult(status: 255, stderr: "Host key verification failed.\n")
        }
        let s = SFTPSession(server: V15SessionTests.srv, directory: V15SessionTests.dir, runner: run)
        guard case .failed(.other(let msg)) = await s.connect() else { Issue.record("expected other"); return }
        #expect(msg.contains("Bad configuration option"))
        #expect(run.kinds == ["master", "resolve"])
    }
}
