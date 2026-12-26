import Testing
import Foundation
@testable import KryCommanderCore

/// The AppKit glue cannot be built here, so these read the sources: they pin the safety rules that must not regress (V15-AC-17..20).
@Suite struct V15AppSourceTests {
    static var dir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/KryCommander")
    }
    static func text(_ f: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) }

    @Test("V15-AC-20 the permanent-delete sheet has no confirming default button; Trust never is the default either")
    func noDefaultConfirm() throws {
        for (file, key) in [("RemoteDeleteSheet.swift", "sftp.delete.confirm"), ("HostKeySheet.swift", "sftp.hostKey.trust")] {
            let line = try #require(try Self.text(file).split(separator: "\n").first { $0.contains(key) }, "\(file) has no \(key) button")
            #expect(!line.contains("defaultAction") && !line.contains("keyboardShortcut"), "\(file): \(line)")
        }
        let delete = try Self.text("RemoteDeleteSheet.swift")
        #expect(delete.contains("SheetButtons(cancel: cancel, primary: confirm, primaryTitle: L(\"sftp.delete.confirm\"), destructive: true)"))
    }

    @Test("V15-AC-17 a saved sftp server is routed to the SFTP pane before any mount; no URL with embedded credentials in the app sources")
    func routingAndSecrets() throws {
        let net = try Self.text("MainWindow+Network.swift")
        let route = try #require(net.range(of: "if !s.isMountable { openSFTP(s")), mount = try #require(net.range(of: "mounter.mount(s)"))
        #expect(route.lowerBound < mount.lowerBound)
        let re = try NSRegularExpression(pattern: #"[a-z]+://[^/\s"@:]+:[^/\s"@]+@"#)
        for f in try FileManager.default.contentsOfDirectory(atPath: Self.dir.path) where f.hasSuffix(".swift") {
            let t = try Self.text(f)
            #expect(re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) == nil, Comment(rawValue: "credential-like URL in \(f)"))
        }
    }

    @Test("V15-AC-18 the connect path never writes ~/.ssh/known_hosts and asks for no password")
    func hostKeys() throws {
        for f in ["MainWindow+SFTP.swift", "SFTPPane.swift", "HostKeySheet.swift"] {
            let t = try Self.text(f)
            #expect(!t.contains("known_hosts\")") && !t.contains("SecureField") && !t.contains("askpass"), Comment(rawValue: f))
        }
    }
}

extension V15AppSourceTests {
    @Test("V15-AC-35 the URL handler goes through the Core parser and resolver, never a shell or file operation; build.sh registers the scheme")
    func urlHandlerSafety() throws {
        let src = try Self.text("MainWindow+Automation.swift")
        #expect(src.contains("AutomationURL.parse(") && src.contains("AutomationResolver.resolve("))
        for banned in ["Process(", "/bin/sh", "trashItem", "removeItem", "moveItem", "copyItem", "ops.run("] { #expect(!src.contains(banned), "\(banned)") }
        let build = try String(contentsOf: Self.dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build.sh"), encoding: .utf8)
        #expect(build.contains("CFBundleURLSchemes") && build.contains("<string>krycommander</string>"))
    }
}
