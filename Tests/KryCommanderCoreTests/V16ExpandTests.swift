import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V16ExpandTests {
    static let nasty = ["a b", "it's", "$(touch CANARY1)", "`touch CANARY2`", "';touch CANARY3;'", "-rf", "%s%d", "žluť 😀",
                        "line1\nline2", ";touch CANARY4", "--help"]
    static func shells() -> [String] { ["/bin/sh", "/bin/zsh", "/usr/bin/zsh"].filter { FileManager.default.isExecutableFile(atPath: $0) } }

    func ctx(_ t: TempDir, marked: [String]) -> ExpandContext {
        ExpandContext(cursor: marked.first.map { t.url.appendingPathComponent($0) }, marked: marked.map { t.url.appendingPathComponent($0) },
                      folder: t.url, otherFolder: URL(fileURLWithPath: "/o"))
    }

    @Test("V16-AC-05 .literal keeps unknown placeholders and a trailing percent; %% still collapses; .error is unchanged")
    func literal() throws {
        let c = ExpandContext(cursor: nil, folder: URL(fileURLWithPath: "/f"))
        #expect(try UserCommand.expand("date +%Y-%m", context: c, unknown: .literal) == "date +%Y-%m")
        // plan example `date +%Y-%m-%d`: %d IS a placeholder (active folder), so the day is written %%d
        #expect(try UserCommand.expand("date +%Y-%m-%d", context: c, unknown: .literal) == "date +%Y-%m-'/f'")
        #expect(try UserCommand.expand("date +%Y-%m-%%d", context: c, unknown: .literal) == "date +%Y-%m-%d")
        #expect(try UserCommand.expand("echo 50%", context: c, unknown: .literal) == "echo 50%")
        #expect(try UserCommand.expand("echo %%Y %d", context: c, unknown: .literal) == "echo %Y '/f'")
        #expect(try UserCommand.expand("%%%Y", context: c, unknown: .literal) == "%%Y")
        #expect(throws: CoreError.self) { try UserCommand.expand("date +%Y", context: c) }
        #expect(throws: CoreError.self) { try UserCommand.expand("50%", context: c, unknown: .error) }
    }

    @Test("V16-AC-05 %s with hostile names: real shells print each name back byte for byte, no canary file is created (0 canaries)")
    func canaries() throws {
        let t = try TempDir.make()
        let names = Self.nasty.filter { !$0.contains("/") }
        for n in names { try t.add(n, .file("x")) }
        let shells = Self.shells()
        #expect(!shells.isEmpty)
        for shell in shells {
            let expanded = try UserCommand.expand("printf '%%s\\0' %s", context: ctx(t, marked: names), unknown: .literal)
            let r = try V14UserCommandTests.run(shell, expanded, cwd: t.url)
            let got = r.out.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
            #expect(got == names.map { t.url.appendingPathComponent($0).path }, "\(shell)")
            // a name that contains placeholder text is not expanded a second time
            #expect(got.contains(t.url.appendingPathComponent("%s%d").path))
        }
        // the whole path the app uses: UserCommand.argv = /bin/zsh -lc <expanded>
        if let zsh = Self.shells().first(where: { $0.hasSuffix("zsh") }) {
            let argv = UserCommand.argv(try UserCommand.expand("printf '%%s\\0' %s", context: ctx(t, marked: names), unknown: .literal))
            let p = Process(); p.executableURL = URL(fileURLWithPath: zsh); p.arguments = Array(argv.dropFirst()); p.currentDirectoryURL = t.url
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            try p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            #expect(d.split(separator: 0, omittingEmptySubsequences: false).dropLast().count == names.count)
        }
        for i in 1...4 { #expect(!t.exists("CANARY\(i)"), "canary \(i) was executed") }
        #expect(!FileManager.default.fileExists(atPath: "x"))
    }

    static let hostile = ["$(touch CANARY5)", "a\\'$(touch CANARY6)'", "`touch CANARY7`"]

    @Test("V16-AC-05 a value placeholder inside the user's quotes or right after $ or a backslash is refused; %% is always fine")
    func quoted() throws {
        let c = ExpandContext(cursor: URL(fileURLWithPath: "/f/a b"), folder: URL(fileURLWithPath: "/f"), otherFolder: URL(fileURLWithPath: "/o"))
        let bad = ["printf '%s\\n' x", "echo \"%s\"", "git log --format='%s'", "date '+%d'", "echo $%s", "ls \\%s", "echo \"x%dy\"", "echo '%f'",
                   "echo \"%F\"", "echo 'a' '%o'", "echo \"it's\" \"%s\""]
        for t in bad { #expect(throws: CoreError.self, "\(t)") { try UserCommand.expand(t, context: c, unknown: .literal) } }
        #expect(throws: CoreError.placeholderQuoted("%s")) { try UserCommand.expand("echo '%s'", context: c, unknown: .literal) }
        #expect(try UserCommand.expand("date +%Y-%m-%d", context: c, unknown: .literal) == "date +%Y-%m-'/f'")
        #expect(try UserCommand.expand("ls %s", context: c, unknown: .literal) == "ls '/f/a b'")
        #expect(try UserCommand.expand("printf '%%s\\n' %s", context: c, unknown: .literal) == "printf '%s\\n' '/f/a b'")
        #expect(try UserCommand.expand("echo \"%%d\" 'it'\\''s' %d \\' %o", context: c, unknown: .literal) == "echo \"%d\" 'it'\\''s' '/f' \\' '/o'")
        #expect(try UserCommand.expand("echo '%Y' \"%Q\" 100%", context: c, unknown: .literal) == "echo '%Y' \"%Q\" 100%")   // unknown stays literal
        // the user-command path (.error) is unchanged
        #expect(try UserCommand.expand("echo '%s'", context: c) == "echo ''/f/a b''")
    }

    @Test("V16-AC-05 accepted templates with hostile names: real sh, bash and zsh (-c and -lc) create 0 canaries")
    func acceptedCanaries() throws {
        let t = try TempDir.make()
        for n in Self.hostile { try t.add(n, .file("x")) }
        var ran = 0
        for shell in ["/bin/sh", "/bin/bash", "/usr/bin/bash", "/bin/zsh", "/usr/bin/zsh"] where FileManager.default.isExecutableFile(atPath: shell) {
            for tmpl in ["ls %s", "printf '%%s\\n' %s", "echo +%Y-%m-%d %s", "echo %s%d"] {
                let expanded = try UserCommand.expand(tmpl, context: ctx(t, marked: Self.hostile), unknown: .literal)
                for flag in ["-c", "-lc"] {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: shell); p.arguments = [flag, expanded]; p.currentDirectoryURL = t.url
                    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                    try p.run(); p.waitUntilExit(); ran += 1
                }
            }
        }
        #expect(ran > 0)
        for i in 5...7 { #expect(!t.exists("CANARY\(i)"), "canary \(i) was executed") }
    }

    static let evaluated = ["echo $'it\\'s %s'", "echo $'\\' %s '", "echo $((%s))", "echo $(( %s ))", "echo $((%F+1))", "echo $[%s]", "(( %F ))",
                            "let x=%F", "a[%F]=1", "echo ${a[%F]}", "echo $(( a[%F] ))", "x=1; let y=%s",
                            "echo '\\'' %s"]   // the last one: `\` is no escape inside '…'

    @Test("V16-AC-05 ANSI-C quotes honour \\' and arithmetic, subscripts and let evaluate their operand: a value placeholder there is refused")
    func evaluated() throws {
        let c = ExpandContext(cursor: URL(fileURLWithPath: "/f/a b"), folder: URL(fileURLWithPath: "/f"), otherFolder: URL(fileURLWithPath: "/o"))
        for t in Self.evaluated { #expect(throws: CoreError.self, "\(t)") { try UserCommand.expand(t, context: c, unknown: .literal) } }
        for t in ["[[ -n %s ]]", "$(echo %s)", "echo {%s,b}", "for f in %s; do echo $f; done", "echo $'don\\'t' %s", "echo $(( 1+2 )) %s", "echo a[b] %s",
                  "let x=1; echo %s", "echo $((1)) $(echo %s)"] {
            #expect(throws: Never.self, "\(t)") { _ = try UserCommand.expand(t, context: c, unknown: .literal) }
        }
        // after a backslash-percent pair the escape state is spent: `\%` stays, the path is quoted normally
        #expect(try UserCommand.expand("\\%%%s", context: c, unknown: .literal) == "\\%'/f/a b'")
        #expect(try UserCommand.expand("echo $'don\\'t' %s", context: c, unknown: .literal) == "echo $'don\\'t' '/f/a b'")
    }

    @Test("V16-AC-05 accepted templates with hostile names (incl. arithmetic and ANSI-C lookalikes): real sh, dash, bash, zsh create 0 canaries")
    func acceptedCanariesMore() throws {
        let hostile = ["$(touch CANARY8)", "x[$(touch CANARY9)]", "\"$(touch CANARY10)\"", "`touch CANARY11`"]
        let t = try TempDir.make()
        for n in hostile { try t.add(n, .file("x")) }
        var ran = 0
        for shell in ["/bin/sh", "/bin/dash", "/usr/bin/dash", "/bin/bash", "/usr/bin/bash", "/bin/zsh", "/usr/bin/zsh"] where FileManager.default.isExecutableFile(atPath: shell) {
            for tmpl in ["ls %s", "printf '%%s\\n' %s", "date +%Y-%m-%d", "[[ -n %s ]]", "$(echo %s)", "echo $'don\\'t' %s"] {
                let expanded = try UserCommand.expand(tmpl, context: ctx(t, marked: hostile), unknown: .literal)
                for flag in ["-c", "-lc"] {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: shell); p.arguments = [flag, expanded]; p.currentDirectoryURL = t.url
                    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                    try p.run(); p.waitUntilExit(); ran += 1
                }
            }
        }
        #expect(ran > 0)
        for i in 8...11 { #expect(!t.exists("CANARY\(i)"), "canary \(i) was executed") }
    }

    @Test("V16-AC-06 forPanes: remote or archive active pane refused; remote or archive other pane gives no %o but %s works")
    func panes() throws {
        func e(_ p: String) -> Entry {
            Entry(url: URL(fileURLWithPath: p), name: (p as NSString).lastPathComponent, kind: .file, size: 1,
                  modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false, mark: .none)
        }
        let a = e("/f/a"), f = URL(fileURLWithPath: "/f"), o = URL(fileURLWithPath: "/o")
        #expect(throws: CoreError.noTarget("archive")) {
            try ExpandContext.forPanes(cursor: a, targets: [a], hasMarks: false, folder: f, activeIsArchive: true, otherFolder: o, otherIsLocal: true) }
        #expect(throws: CoreError.noTarget("sftp")) {
            try ExpandContext.forPanes(cursor: a, targets: [a], hasMarks: false, folder: f, activeIsArchive: false, activeIsRemote: true, otherFolder: o, otherIsLocal: true) }
        let c = try ExpandContext.forPanes(cursor: a, targets: [a], hasMarks: false, folder: f, activeIsArchive: false, otherFolder: o, otherIsLocal: false)
        #expect(throws: CoreError.noTarget("%o")) { try UserCommand.expand("ls %o", context: c) }
        #expect(try UserCommand.expand("ls %s", context: c) == "ls '/f/a'")
    }

    @Test("V16-AC-06 both app callers pass otherIsLocal with remote == nil and the active pane's remote state")
    func callers() throws {
        for f in ["MainWindow+UserCommands.swift", "MainWindow+CommandLine.swift"] {
            guard let t = try? V15AppSourceTests.text(f) else { #expect(f == "MainWindow+CommandLine.swift"); continue }
            #expect(t.contains("other.zip == nil && other.remote == nil"), "\(f)")
            #expect(t.contains("activeIsRemote: pane.remote != nil"), "\(f)")
        }
    }
}
