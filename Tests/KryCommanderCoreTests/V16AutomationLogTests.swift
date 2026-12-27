import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V16AutomationLogTests {
    static func line(_ url: String, _ o: AutomationOutcome) -> String { AutomationLog.line(url: url, outcome: o) }
    static func refusal(_ url: String) -> String {
        do { _ = try AutomationURL.parse(url, home: "/h"); return "parsed" } catch { return line(url, .refused(error)) }
    }

    @Test("V16-AC-15 accepted open: only the last component, no folder, no escapes")
    func acceptedOpen() {
        let l = Self.line("krycommander://open?path=%2FUsers%2Fa%2Fsecret%2Fplan.pdf&pane=left", .accepted(.reveal(folder: "/Users/a/secret", name: "plan.pdf", pane: .left)))
        #expect(l == "result=accepted action=reveal pane=left target=plan.pdf")
        for bad in ["/Users", "secret", "%"] { #expect(!l.contains(bad), "\(bad)") }
        #expect(Self.line("krycommander://open?path=/tmp", .accepted(.navigate(folder: "/tmp", pane: nil))) == "result=accepted action=open target=tmp")
        #expect(Self.line("krycommander://command?id=viewTree", .accepted(.command(id: "viewTree"))) == "result=accepted action=command id=viewTree")
    }

    @Test("V16-AC-15 each refusal reason maps as decided")
    func reasons() {
        #expect(Self.line("krycommander://open?path=/a", .throttled) == "result=refused action=open target=a reason=throttled")
        #expect(Self.line("krycommander://open?path=/a", .sheetOpen).hasSuffix("reason=sheetOpen"))
        #expect(Self.line("krycommander://open?path=/a/b", .refused(.notFound("/a/b"))) == "result=refused action=open target=b reason=notFound")
        #expect(Self.refusal("krycommander://command?id=trash") == "result=refused action=command id=trash reason=notAllowed")
        #expect(Self.line("krycommander://x", .refused(.io(path: "/p", message: "m"))).hasSuffix("reason=error"))
        for (url, why) in [("krycommander://delete?path=/x", "action"), ("krycommander://open?path=/a/../b", "dot component"), ("krycommander://open?path=rel", "relative path"),
                           ("krycommander://open?path=/x&z=1", "key"), ("http://open?path=/x", "scheme"), ("krycommander://open?path=/x#f", "fragment"),
                           ("krycommander://open", "path"), ("krycommander://open?path=/x&pane=mid", "pane"), ("krycommander://command", "id"),
                           ("krycommander://open?path=/a%00b", "control character"), ("krycommander://open?path=%ZZ", "encoding"), ("krycommander://open?path=/x&path=/y", "repeated key")] {
            #expect(Self.refusal(url).hasSuffix("reason=invalid:" + why.replacingOccurrences(of: " ", with: "?")), "\(url)")
        }
    }

    @Test("V16-AC-15 path redaction: nested, trailing slash, root, dots stay as a name")
    func redaction() {
        #expect(AutomationLog.lastComponent("/a/b/c.txt") == "c.txt")
        #expect(AutomationLog.lastComponent("/a/b/") == "b")
        #expect(AutomationLog.lastComponent("/a/b///") == "b")
        #expect(AutomationLog.lastComponent("/") == nil)
        #expect(AutomationLog.lastComponent("") == nil)
        #expect(AutomationLog.lastComponent("/only") == "only")
        #expect(Self.line("krycommander://open?path=/", .accepted(.navigate(folder: "/", pane: nil))) == "result=accepted action=open")
        #expect(Self.line("krycommander://open?path=/a/b/", .accepted(.navigate(folder: "/a/b", pane: nil))).hasSuffix("target=b"))
    }

    @Test("V16-AC-15 query values never reach the line, except a pane or a registry id")
    func queryStripping() {
        let l = Self.line("krycommander://command?id=../../x&token=hunter2&pane=left", .refused(.invalidAutomationURL("key")))
        #expect(l == "result=refused action=command pane=left id=? reason=invalid:key")
        #expect(!l.contains("hunter2") && !l.contains("token") && !l.contains(".."))
        let l2 = Self.line("krycommander://open?path=/a/b.txt&secret=abc%20def&pane=bogus", .refused(.invalidAutomationURL("key")))
        #expect(!l2.contains("abc") && !l2.contains("secret") && !l2.contains("bogus") && !l2.contains("pane="))
    }

    @Test("V16-AC-15 hostile URLs give one short line without slash, percent, control or bidi characters")
    func hostile() {
        let long = "krycommander://open?path=/" + String(repeating: "a", count: 4_000)
        var urls = [long, "krycommander://open?path=/x/\u{202E}evil\u{2066}\u{0007}\u{85}\nname", "krycommander://open?path=%2Fa%2F%0Ab%E2%80%AEc", "krycommander://open?path=/a%252Fb%2500c",
                    "", "krycommander://", "KRYCOMMANDER://OPEN?path=/q", "krycommander://open?path=%FF%FE", "krycommander://open?path&id", "krycommander://open?=&&=",
                    "krycommander://open?path=/a b c", "krycommander://command?id=%2e%2e%2fx", "krycommander://command?id=" + String(repeating: "z", count: 5_000),
                    "krycommander://open?path=/%E2%80%8E/x%E2%80%8Fy", "krycommander://open?path=/x\u{0}y", "krycommander://reveal?path=/a=b/c=d"]
        urls += (0..<12).map { "krycommander://open?path=/p\($0)/\(String(repeating: "é", count: 40 + $0))?q=\($0)&pane=left" }
        for u in urls {
            for o in [AutomationOutcome.throttled, .refused(.invalidAutomationURL("action")), .accepted(.navigate(folder: "/x", pane: nil))] {
                let l = Self.line(u, o)
                #expect(l.count <= 200 && !l.contains("/") && !l.contains("%") && !l.contains("\n"), "\(u.prefix(60).debugDescription) → \(l)")
                #expect(!l.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) || $0.value == 0x200E || $0.value == 0x200F || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) })
            }
        }
        #expect(Self.line(long, .throttled).contains("target=" + String(repeating: "a", count: 64) + " "))   // cut to 64
    }
}
