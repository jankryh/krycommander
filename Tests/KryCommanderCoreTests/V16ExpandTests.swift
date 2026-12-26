import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V16ExpandTests {
    func ctx(_ cursor: String = "/f/a b", marked: [String] = [], folder: String = "/f", other: String? = "/o") -> ExpandContext {
        ExpandContext(cursor: URL(fileURLWithPath: cursor), marked: marked.map { URL(fileURLWithPath: $0) }, folder: URL(fileURLWithPath: folder),
                      otherFolder: other.map { URL(fileURLWithPath: $0) })
    }
    /// The template part of the script (without the preamble line).
    func script(_ t: String, _ c: ExpandContext, _ m: UserCommand.UnknownPlaceholder = .literal) throws -> String {
        let s = try UserCommand.expand(t, context: c, unknown: m).script
        return String(s[s.index(after: s.firstIndex(of: "\n")!)...])
    }

    @Test("V16-AC-05 .literal keeps unknown placeholders and a trailing percent; %% still collapses; .error is unchanged")
    func literal() throws {
        let c = ExpandContext(cursor: nil, folder: URL(fileURLWithPath: "/f"))
        #expect(try script("date +%Y-%m", c) == "date +%Y-%m")
        // `%d` IS a placeholder (active folder): the documented example is date '+%Y-%m-%d', or %%d for the day
        #expect(try script("date +%Y-%m-%d", c) == #"date +%Y-%m-"${_kc_d}""#)
        #expect(try script("date '+%Y-%m-%d'", c) == "date '+%Y-%m-%d'")
        #expect(try script("date +%Y-%m-%%d", c) == "date +%Y-%m-%d")
        #expect(try script("echo 50%", c) == "echo 50%")
        #expect(try script("echo %%Y %d", c) == #"echo %Y "${_kc_d}""#)
        #expect(try script("%%%Y", c) == "%%Y")
        #expect(throws: CoreError.self) { try UserCommand.expand("date +%Y", context: c) }
        #expect(throws: CoreError.self) { try UserCommand.expand("50%", context: c, unknown: .error) }
    }

    @Test("V16-AC-05 the reference is quoted outside quotes, bare inside double quotes, and a name never appears in the script")
    func references() throws {
        let c = ctx()
        #expect(try script("x%sy", c) == #"x"${_kc_s[@]}"y"#)
        #expect(try script(#"echo "x%sy" "%F" $"a%d""#, c) == #"echo "x${_kc_s[@]}y" "${_kc_F}" $"a${_kc_d}""#)
        #expect(try script("ls %f %F %d %o %s", c) == #"ls "${_kc_f}" "${_kc_F}" "${_kc_d}" "${_kc_o}" "${_kc_s[@]}""#)
        let e = try UserCommand.expand("ls %f %F %d %o %s", context: ctx(marked: ["/f/a b", "/f/c"]))
        #expect(e.values == ["/f", "/o", "/f/a b", "a b", "/f/a b", "/f/c"])
        for v in e.values where v.count > 2 { #expect(!e.script.contains(v), "\(v)") }
                #expect(e.script.hasPrefix(#"_kc_d=$1 _kc_o=$2 _kc_f=$3 _kc_F=$4; shift 4; _kc_s=("$@")"# + "\n"))
    }

    @Test("V16-AC-05 a slot holds its value only when the template uses it; %s defaults to the cursor item")
    func slots() throws {
        #expect(try UserCommand.expand("echo %d", context: ctx()).values == ["/f", "", "", ""])
        #expect(try UserCommand.expand("echo %F", context: ctx()).values == ["", "", "", "a b"])
        #expect(try UserCommand.expand("echo %s", context: ctx()).values == ["", "", "", "", "/f/a b"])
        #expect(try UserCommand.expand("echo hi", context: ctx()).values == ["", "", "", ""])
        // an unused slot with a hostile value must not trip the value rule
        let c = ExpandContext(cursor: URL(fileURLWithPath: "/f/ok"), folder: URL(fileURLWithPath: "/f=x"))
        #expect(try UserCommand.expand("echo %F", context: c).values[3] == "ok")
    }

    @Test("V16-AC-05 a used value with $, a backtick, =, ++ or -- is refused in both modes; other shell characters are fine")
    func unsafeNames() throws {
        for bad in ["$(touch C1)", "a`touch C2`b", "x[$(touch C3)]", "PATH=0", "$RECYCLE.BIN", "a=b.txt", "PATH++", "++PATH", "PATH ++", "path--", "c++", "Notepad++", "a--b.txt"] {
            for m in [UserCommand.UnknownPlaceholder.literal, .error] {
                let c = ctx("/f/\(bad)", marked: ["/f/ok", "/f/\(bad)"])
                for t in ["ls %F", "ls %f", "ls %s"] {
                    #expect(throws: CoreError.unsafeName(bad), "\(t) \(bad)") { try UserCommand.expand(t, context: c, unknown: m) }
                }
                #expect(throws: CoreError.unsafeName(bad)) { try UserCommand.expand("ls %d", context: ctx(folder: "/f/\(bad)"), unknown: m) }
                #expect(throws: CoreError.unsafeName(bad)) { try UserCommand.expand("ls %o", context: ctx(other: "/f/\(bad)"), unknown: m) }
            }
        }
        for ok in ["a b.txt", "it's", "Report (1).pdf", "Tom & Jerry.mp4", "x;y|z", "\"q\"", "a\\b", "-rf", "*?[x]", "l1\nl2"] {
            _ = try UserCommand.expand("ls %f %F %s", context: ctx("/f/\(ok)"))
        }
    }

    @Test("V16-AC-05 more than 256 KiB of values in total is refused; below it is fine")
    func tooMany() throws {
        func marked(_ n: Int) -> [String] { (0..<n).map { "/f/\(String(repeating: "a", count: 200))\($0)" } }   // ~210 bytes each
        _ = try UserCommand.expand("ls %s", context: ctx(marked: marked(1000)))
        for m in [UserCommand.UnknownPlaceholder.literal, .error] {
            #expect(throws: CoreError.tooManyTargets(2000)) { try UserCommand.expand("ls %s", context: ctx(marked: marked(2000)), unknown: m) }
        }
        _ = try UserCommand.expand("echo hi", context: ctx(marked: marked(2000)))   // marks do not count unless %s is used
    }

    @Test("V16-AC-05 values reach real shells byte for byte through argv, in -c and -lc (bash, zsh)")
    func valuesIntact() throws {
        let names = ["a b", "it's", "-rf", "%s%d", "žluť 😀", "line1\nline2", ";touch CANARY4", "-help", "*?[x]", "Report (1).pdf", "x&y|z", "a\\b", "\"q\""]
        let t = try TempDir.make()
        let c = ExpandContext(cursor: t.url.appendingPathComponent(names[0]), marked: names.map { t.url.appendingPathComponent($0) },
                              folder: t.url, otherFolder: t.url.appendingPathComponent("other dir"))
        let want = [c.cursor!.path, names[0]] + names.map { t.url.appendingPathComponent($0).path } + [t.url.path, t.url.appendingPathComponent("other dir").path]
        #expect(!ShellRun.shells.isEmpty)
        for m in [UserCommand.UnknownPlaceholder.literal, .error] {
            let e = try UserCommand.expand(#"printf '%%s\0' %f %F %s %d %o"#, context: c, unknown: m)
            for shell in ShellRun.shells {
                for flag in ShellRun.flags(shell) {
                    #expect(ShellRun.words(try ShellRun.run(shell, flag, e, cwd: t.url).out) == want, "\(shell) \(flag)")
                }
            }
        }
        #expect(!t.exists("CANARY4"))
    }

    @Test("V16-AC-05 a placeholder inside single quotes or ANSI-C quotes stays literal on the command line and is an error for user commands")
    func singleQuotes() throws {
        let c = ctx()
        for t in ["printf '%s\\n' x", "git log --format='%s'", "date '+%d'", "echo '%f'", "echo 'a' '%o'", "echo $'a %s b'", "echo $'it\\'s %F'", "cat <<<'%s'"] {
            let lit = try script(t, c)
            #expect(lit.contains("%") && !lit.contains("${"), "\(t) -> \(lit)")
            #expect(throws: CoreError.self, "\(t)") { try UserCommand.expand(t, context: c, unknown: .error) }
        }
        #expect(throws: CoreError.placeholderQuoted("%s")) { try UserCommand.expand("echo '%s'", context: c, unknown: .error) }
        #expect(try script("printf '%%s\\n' %s", c) == #"printf '%s\n' "${_kc_s[@]}""#)
        #expect(try script("echo \"%%d\" 'it'\\''s' %d \\' %o", c) == #"echo "%d" 'it'\''s' "${_kc_d}" \' "${_kc_o}""#)
        #expect(try script("echo '%Y' \"%Q\" 100%", c) == "echo '%Y' \"%Q\" 100%")
        // an unterminated quote is the shell's business: the text stays as written
        #expect(try script("echo '%s", c) == "echo '%s")
    }

    @Test("V16-AC-05 a placeholder after a backslash, right after $, or inside ${…} is refused in both modes")
    func refused() throws {
        let c = ctx()
        for t in ["ls \\%s", "echo $%s", "echo \"$%s\"", "echo ${x:-%s}", "echo \"${x:-%s}\"", "echo ${a[%F]}", "echo ${x:%F}", "echo ${x:-${y:-%s}}", "echo \"a\\%s\""] {
            for m in [UserCommand.UnknownPlaceholder.literal, .error] {
                #expect(throws: CoreError.placeholderQuoted(String(t.firstIndex(of: "%").map { t[$0...].prefix(2) }!)), "\(t) \(m)") {
                    try UserCommand.expand(t, context: c, unknown: m) }
            }
        }
        // the escape and the brace state are spent after they end
        #expect(try script("\\%%%s", c) == #"\%"${_kc_s[@]}""#)
        #expect(try script("echo ${x} %s", c) == #"echo ${x} "${_kc_s[@]}""#)
        #expect(try script("echo $'don\\'t' %s", c) == #"echo $'don\'t' "${_kc_s[@]}""#)
        #expect(try script("echo $(( 1+2 )) %s $(echo %F)", c) == #"echo $(( 1+2 )) "${_kc_s[@]}" $(echo "${_kc_F}")"#)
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
        #expect(try UserCommand.expand("ls %s", context: c).values.last == "/f/a")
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
