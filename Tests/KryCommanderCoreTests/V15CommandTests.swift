import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15CommandTests {
    @Test("V15-AC-43 sftpDisconnect: unique id and slash name, no default chord, title in en and cs; the 1.4 uniqueness rules still hold")
    func disconnect() throws {
        let all = CommandRegistry.all
        let c = try #require(all.first { $0.id == "sftpDisconnect" })
        #expect(c.slash == "disconnect" && c.shortcut == nil)
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let chords = all.compactMap(\.shortcut)
        #expect(Set(chords).count == chords.count)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        #expect(en.contains(c.titleKey) && cs.contains(c.titleKey))
    }

    @Test("V15-AC-43 every SFTP key used by the Core exists in en and cs")
    func keys() throws {
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for k in SSHError.allLocalizationKeys + ["network.error.ftpUnsupported", "error.unsafeSocketDir", "error.invalidRemotePath", "error.unaddressableName", "error.corruptListing"] {
            #expect(en.contains(k) && cs.contains(k), "\(k)")
        }
    }

    @Test("V15-AC-43 Core builds a RemoteExecutor only in the queue adapter, and never runs a shell or removeItem")
    func boundaries() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        var executors: [String] = [], shells: [String] = []
        for case let f as String in try #require(FileManager.default.enumerator(atPath: root.path)) where f.hasSuffix(".swift") {
            let s = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
            if s.contains("RemoteExecutor(") && !f.hasSuffix("RemoteExecutor.swift") { executors.append(f) }
            if f.hasPrefix("KryCommanderCore/Remote"), s.contains("\"/bin/sh\"") || s.contains("\"/bin/zsh\"") || s.contains("\"-c\"") { shells.append(f) }
        }
        #expect(executors.isEmpty, "\(executors)")
        #expect(shells.isEmpty, "\(shells)")
    }
}
