import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14ColumnTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static func e(_ n: String, kind: EntryKind = .file, created: Date? = nil, perms: UInt16? = nil, owner: String? = nil) -> Entry {
        Entry(url: URL(fileURLWithPath: "/p/\(n)"), name: n, kind: kind, size: kind == .directory ? nil : 1, modified: t0,
              isHidden: false, isPackage: false, mark: .none, created: created, permissions: perms, owner: owner)
    }
    func names(_ es: [Entry], _ key: SortKey, asc: Bool? = nil, kind: @escaping (Entry) -> String = { _ in "" }) -> [String] {
        sorted(es, by: SortSpec(key: key, ascending: asc), kind: kind).map(\.name)
    }

    @Test("V14-AC-28 listing fills created, permissions and owner (created may be nil on Linux)")
    func listing() throws {
        let t = try TempDir.make(["a.txt": .file("x"), "d": .folder])
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: t.path("a.txt").path)
        let es = try DirectoryLister().list(t.url, showHidden: true)
        let a = try #require(es.first { $0.name == "a.txt" }), d = try #require(es.first { $0.name == "d" })
        #expect(a.permissions == 0o640 && d.permissions != nil && a.owner?.isEmpty == false)
        // No passwd entry (CI runs as uid 1001) → the numeric uid, like `ls -l`.
        #expect(a.owner == FileInfo.owner(from: try FileManager.default.attributesOfItem(atPath: t.path("a.txt").path)))
        if let c = a.created { #expect(abs(c.timeIntervalSinceNow) < 3600) }
    }

    @Test("V14-AC-28 Display.permissions: files, folders, links, setuid / setgid / sticky")
    func permissions() {
        #expect(Display.permissions(0o644, kind: .file) == "-rw-r--r--")
        #expect(Display.permissions(0o755, kind: .directory) == "drwxr-xr-x")
        #expect(Display.permissions(0o755, kind: .symlink) == "lrwxr-xr-x")
        #expect(Display.permissions(0o000, kind: .file) == "----------" && Display.permissions(0o777, kind: .file) == "-rwxrwxrwx")
        #expect(Display.permissions(0o4755, kind: .file) == "-rwsr-xr-x" && Display.permissions(0o4644, kind: .file) == "-rwSr--r--")
        #expect(Display.permissions(0o2755, kind: .file) == "-rwxr-sr-x" && Display.permissions(0o2745, kind: .file) == "-rwxr-Sr-x")
        #expect(Display.permissions(0o1777, kind: .directory) == "drwxrwxrwt" && Display.permissions(0o1776, kind: .directory) == "drwxrwxrwT")
    }

    @Test("V14-AC-28 Display.fileExtension: after the last dot; empty for folders, dot-files and dotless names")
    func extensionRule() {
        let f = { (n: String) in Display.fileExtension(Self.e(n)) }
        #expect(f("archive.tar.gz") == "gz" && f("a.TXT") == "TXT" && f("noext") == "" && f(".bashrc") == "" && f("end.") == "")
        #expect(f(".config.bak") == "bak" && f("žluť.čšž") == "čšž")
        #expect(Display.fileExtension(Self.e("Pictures.d", kind: .directory)) == "")
    }

    @Test("V14-AC-29 every new key sorts ascending and descending, folders first, ties by name, missing created last")
    func sorting() {
        let d = { (s: Double) in Self.t0.addingTimeInterval(s) }
        let es = [Self.e("b.zip", created: d(20), perms: 0o644, owner: "root"), Self.e("a.txt", created: d(30), perms: 0o755, owner: "adam"),
                  Self.e("c.md", created: nil, perms: 0o600, owner: "root"), Self.e("d.txt", created: d(10), perms: 0o644, owner: nil),
                  Self.e("zdir", kind: .directory, created: d(5), perms: 0o755, owner: "zed")]
        #expect(names(es, .ext, asc: true) == ["zdir", "c.md", "a.txt", "d.txt", "b.zip"], "ext asc, tie by name")
        #expect(names(es, .ext, asc: false) == ["zdir", "b.zip", "a.txt", "d.txt", "c.md"])
        #expect(names(es, .owner, asc: true) == ["zdir", "d.txt", "a.txt", "b.zip", "c.md"], "no owner first, then adam, root (tie by name)")
        #expect(names(es, .owner, asc: false) == ["zdir", "b.zip", "c.md", "a.txt", "d.txt"])
        #expect(names(es, .permissions, asc: true) == ["zdir", "c.md", "b.zip", "d.txt", "a.txt"])
        #expect(names(es, .permissions, asc: false) == ["zdir", "a.txt", "b.zip", "d.txt", "c.md"])
        #expect(names(es, .created, asc: true) == ["zdir", "d.txt", "b.zip", "a.txt", "c.md"], "nil last")
        #expect(names(es, .created, asc: false) == ["zdir", "a.txt", "b.zip", "d.txt", "c.md"], "nil last when descending too")
        let kinds = ["a.txt": "Text", "b.zip": "Archive", "c.md": "Markdown", "d.txt": "Text", "zdir": "Folder"]
        #expect(names(es, .kind, asc: true, kind: { kinds[$0.name]! }) == ["zdir", "b.zip", "c.md", "a.txt", "d.txt"])
        #expect(names(es, .kind, asc: false, kind: { kinds[$0.name]! }) == ["zdir", "a.txt", "d.txt", "c.md", "b.zip"])
        // the closure is read only for the Kind key
        #expect(names(es, .name, asc: true, kind: { _ in Issue.record("kind read"); return "" }).first == "zdir")
        // default directions and a 1.3 spec
        #expect(SortSpec(key: .created).ascending == false && SortSpec(key: .ext).ascending && SortSpec(key: .owner).ascending)
        let old = try? JSONDecoder().decode(SortSpec.self, from: Data(#"{"key":"size","ascending":false}"#.utf8))
        #expect(old == SortSpec(key: .size, ascending: false))
    }

    @Test("V14-AC-29 PaneState sorts by Kind through the injected closure")
    func paneKind() {
        var p = PaneState(folder: URL(fileURLWithPath: "/"))
        p.load([Self.e("a"), Self.e("b")])
        p.kindName = { $0.name == "a" ? "Zeta" : "Alpha" }
        p.sort = SortSpec(key: .kind, ascending: true)
        #expect(p.visible.map(\.name) == ["b", "a"])
    }

    @Test("V14-AC-30 PaneTabs.columns: per pane, ordered, round-trips; 1.3 file → none; unknown names dropped; hiding the sorted column sorts by name")
    func columnState() throws {
        let home = URL(fileURLWithPath: "/tmp/h")
        var s = WorkspaceState(home: home)
        s.left.show(.created); s.left.show(.ext); s.left.show(.created)
        #expect(s.left.columns == [.ext, .created] && s.right.columns.isEmpty)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: try s.encoded())
        #expect(back.left.columns == [.ext, .created] && back.right.columns.isEmpty)
        var obj = try #require(JSONSerialization.jsonObject(with: try s.encoded()) as? [String: Any])
        var left = try #require(obj["left"] as? [String: Any])
        left["columns"] = nil; obj["left"] = left
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).left.columns.isEmpty)
        left["columns"] = ["owner", "bogus", "owner", "kind"]; obj["left"] = left
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).left.columns == [.kind, .owner])
        left["columns"] = "x"; obj["left"] = left
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj)).left.columns.isEmpty)

        var p = PaneTabs(folder: home); p.show(.owner); p.show(.kind)
        p.current.sort = SortSpec(key: .owner); p.open(); p.current.sort = SortSpec(key: .kind, ascending: false)
        p.cycle(1); p.open() ; p.current.sort = SortSpec(key: .size)
        let h = p.hiding(.owner)
        #expect(h.columns == [.kind])
        #expect(!h.tabs.contains { $0.sort.key == .owner } && h.tabs.contains { $0.sort.key == .kind } && h.tabs.contains { $0.sort.key == .size })
        #expect(p.columns == [.kind, .owner], "hiding(_:) returns a copy")
        #expect(h.hiding(.kind).tabs.allSatisfy { $0.sort.key != .kind })
    }
}

@Suite struct V14ColumnTextTests {
    @Test("V14-AC-31 (Core part) Created prints dd.mm.yyyy in Czech; column titles exist in en and cs")
    func created() throws {
        let d = Date(timeIntervalSince1970: 1_798_070_400 + 3600)   // 2026-12-24 in UTC+1
        let z = TimeZone(identifier: "Europe/Prague")!
        #expect(Display.day(d, in: z, locale: Locale(identifier: "cs")) == "24.12.2026" && Display.day(d, in: z) == "2026-12-24")
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for c in ExtraColumn.allCases { #expect(en.contains("col.\(c.rawValue)") && cs.contains("col.\(c.rawValue)")) }
        for k in ["col.kind.document", "col.kind.file"] { #expect(en.contains(k) && cs.contains(k)) }
    }
}
