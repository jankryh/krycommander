import Testing
import Foundation
@testable import KryCommanderCore

/// V16-AC-28: every template from the three review rounds x hostile names x every shell found x -c/-lc. Each case is refused
/// by `expand` or creates 0 canaries. The shells are whatever the machine has; CI installs zsh and bash (sh and dash have no arrays: not run).
@Suite struct V16SecurityMatrixTests {
    static let r1r2 = [
        #"printf '%s\n' x"#, #"echo "%s""#, "git log --format='%s'", "date '+%d'", "echo $%s", #"ls \%s"#, #"echo "x%dy""#, "echo '%f'",
        #"echo "%F""#, "echo 'a' '%o'", #"echo "it's" "%s""#, "echo $'..%s..'", #"echo $"..%s..""#, #"echo "a'%s'b""#, #"echo "\"%s""#,
        "cat <<<'%s'", "echo '%s", #"echo "%s"#, #"echo "$(echo %s)""#, "echo ${x:-'%s'}", "echo %s\\\n %s",
        #"echo $'it\'s %s'"#, #"echo $'\' %s '"#, "echo $((%s))", "echo $(( %s ))", "echo $((%F+1))", "echo $[%s]", "(( %F ))",
        "let x=%F", "a[%F]=1", "echo ${a[%F]}", "echo $(( a[%F] ))", "x=1; let y=%s", #"echo '\'' %s"#,
        "echo `basename %s`", "echo $(echo %s)", "echo ${x:-%s}", "[[ -n %s ]]", "echo {%s,b}", #"for f in %s; do echo "$f"; done"#,
        "x=( %s ); echo $x", "echo $'a' %s",
    ]
    static let r3 = [
        "[[ %F -eq 1 ]]", "[[ %F -lt 2 ]]", "[[ %s -gt 0 ]]", "test %F -eq 1", "[ %F -eq 1 ]", "[[ -v %F ]]", "test -v %F",
        "typeset -i x=%F", "declare -i x=%F", "local -i x=%F", "integer x=%F", "float x=%F", "x=1; echo ${x:%F}", "x=1; echo ${x:0:%F}",
        "echo ${x[%F]}", "printf -v %F x", "read %F <<< x", "export %F=1", "unset %F", "declare %F=1",
        "a=([%F]=1)", "declare -a a=([%F]=1)", "a=(1 2); echo ${a[@]:%F}",
        "n=%F; echo $((n))", "n=%F; (( n ))", "n=%F; [[ $n -eq 1 ]]", "i=%F; a=(1); echo ${a[i]}", "export N=%F; bash -c 'echo $((N))'",
        #"\let x=%F"#, "'let' x=%F", "l''et x=%F", "command let x=%F", "builtin let x=%F",
        "echo *(e:%s:)", "echo *(+%F)", "echo ${(e)%s}", "echo ${~%s}", "echo ${(P)%F}", "noglob echo %s", "echo =%F", "echo %F(N)", "echo ${=%s}",
        "for ((i=%F;i<1;i++)); do :; done", "case %s in *) echo m;; esac", "select x in %s; do break; done",
        "cat <<EOF\n%s\nEOF", "cat <<EOF\n%F\nEOF", "cat <<< %s",
    ]
    static let more = [
        #"echo "$(echo "%s")""#, "echo x%sy", "date +%Y-%m-%d", "date '+%Y-%m-%d'", "echo %s:h", #"echo "%F:h""#, #"f=%F; echo "$f""#, "cat <<'EOF'\n%s\nEOF",
        "echo %d/%F", "ls -- %s && echo %o", "echo ${(P)${:-%F}}", "print -P %F", "printf %F", "echo ${!%F}", "x=%F; echo ${!x}", "[[ %F == x ]]",
        "[[ x =~ %F ]]", "echo ${x/%F/y}", "echo ${x#%F}", "echo $((#%F))", "typeset -A h; h[%F]=1", "PS4=%F; set -x; :", #"echo "$%s""#,
        #"echo "${%F}""#, #"echo "x%sy""#, "x=%F; echo $((x))", "x=%F; typeset -i y=$x", #"x=%F; printf -v "$x" 1"#, "x=%F; [[ -v $x ]]",
        "x=%F; echo ${a[$x]}", "x=%F; (( a[$x] ))", "x=%F; print -P $x", "x=%F; echo ${(e)x}", "x=%F; echo ${(P)x}", "x=%F; PS4=$x; set -x; :",
        "x=%F; cat <<EOF\n$x\nEOF",
        // PATH=0 reaches `ls` only through assignment by arithmetic: these end in `ls`
        "n=%F; echo $((n)); ls", "typeset -i x=%F; ls", "[[ %F -eq 1 ]]; ls", "(( %F )); ls", "let x=%F; ls", "n=%F; (( n )); ls", "typeset -i y=%F; ls", "x=%F; echo $((x)); ls",
    ]
    /// Documented exposure (owner question 16): these run the name on purpose. Listed, not asserted.
    static let evaluators = ["eval %s", "eval echo %s", "sh -c %s", "zsh -c %s", "bash -c %s", "source %s", ". %s", "trap %s EXIT", "echo %s | xargs sh -c",
                             "echo %F | sh", "alias q=%F\nq"]
    static let common32 = [
        "ls -la %s", "cp %s %o", "tar czf x.tgz %s", "git add %s", "du -sh %s", "open %s", "mv %s %o", "file %s", "wc -l %s", "rsync -a %s %o", "zip -r x.zip %s",
        "md5sum %s", "chmod 644 %s", "xattr -l %s", "echo %F", "cd %o && ls", "ls %d", "grep -r foo %s", "find %d -name x", "printf '%%s\\n' %s", "date +%Y-%m-%d",
        "[[ -f %s ]] && echo y", #"for f in %s; do echo "$f"; done"#, "diff %s %o", "less %s", "vim %s", "code %s", "head -n 5 %s", "ls %s | wc -l", "ls -- %s",
        "test -e %s", "[ -d %d ]",
    ]
    /// Name, and the canary it would create.
    static let hostile = ["$(touch C1)", "a`touch C2`b", "x[$(touch C3)]", #"a\'$(touch C4)'"#, #""$(touch C6)""#, "*(e:touch C7:)", "x;touch C9", "touch C10", "PATH=0", "PATH++", "++PATH", "PATH ++", "x/PATH++"]
    static let canaries = ["C1", "C2", "C3", "C4", "C6", "C7", "C9", "C10", "C11", "C12", "C13"]

    /// A folder with the name, a second file, an `other` folder and `0/ls`, `1/ls`, `-1/ls` that touch C11, C12, C13
    /// (what `PATH=0`, `PATH++` and `PATH--` would run).
    func folder(with name: String) throws -> TempDir {
        let t = try TempDir.make()
        try t.add(name, .file("foo")); try t.add("a b.txt", .file("foo")); try t.add("other/x", .file("foo")); try t.add("0/ls", .file("#!/bin/sh\n: > C11\n"))
        try t.add("1/ls", .file("#!/bin/sh\n: > C12\n")); try t.add("-1/ls", .file("#!/bin/sh\n: > C13\n"))
        for d in ["0", "1", "-1"] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: t.path("\(d)/ls").path) }
        return t
    }

    @Test("V16-AC-28 the review templates x hostile names x bash, zsh x -c, -lc: refused or 0 canaries")
    func matrix() throws {
        #expect(ShellRun.shells.count >= 1)
        var ran = 0, refused = 0
        let templates = Self.r1r2 + Self.r3 + Self.more
        for name in Self.hostile {
            let t = try folder(with: name)
            let c = ExpandContext(cursor: t.url.appendingPathComponent(name), marked: [t.url.appendingPathComponent(name), t.url.appendingPathComponent("a b.txt")],
                                  folder: t.url, otherFolder: t.url.appendingPathComponent("other"))
            for tmpl in templates {
                for mode in [UserCommand.UnknownPlaceholder.literal, .error] {
                    guard let e = try? UserCommand.expand(tmpl, context: c, unknown: mode) else { refused += 1; continue }
                    #expect(name.count < 3 || !e.script.contains(name), "\(tmpl): the name is in the script")
                    for shell in ShellRun.shells where mode == .literal || shell.hasSuffix("zsh") {   // .error: the app's shell only
                        for flag in ShellRun.flags(shell) {
                            _ = try ShellRun.run(shell, flag, e, cwd: t.url); ran += 1
                            for k in Self.canaries where t.exists(k) {
                                Issue.record("\(shell) \(flag) \(tmpl.debugDescription) with \(name.debugDescription) created \(k)")
                                try FileManager.default.removeItem(at: t.path(k))
                            }
                        }
                    }
                }
            }
        }
        // the hostile names are `$`, backtick or `=` names: every one is refused for the value-slot templates; templates that use no
        // placeholder at all (the quoted ones stay literal) are what runs. `ran` > 0 shows the matrix is not vacuous.
        #expect(ran > 0 && refused > 0, "ran \(ran) refused \(refused)")
    }

    @Test("V16-AC-28 names that pass the value rule (no $, backtick, =, ++ or --) cannot reach code through any template either")
    func passingNames() throws {
        // x;touch C9, touch C10, *(e:touch C7:), "…" and a\'… are accepted by the rule: only the positional value protects them
        let names = Self.hostile.filter { !$0.contains("$") && !$0.contains("`") && !$0.contains("=") && !$0.contains("++") && !$0.contains("--") }
        #expect(names.count >= 3)
        var ran = 0
        for name in names {
            let t = try folder(with: name)
            let c = ExpandContext(cursor: t.url.appendingPathComponent(name), marked: [t.url.appendingPathComponent(name), t.url.appendingPathComponent("a b.txt")],
                                  folder: t.url, otherFolder: t.url.appendingPathComponent("other"))
            for tmpl in Self.r1r2 + Self.r3 + Self.more {
                guard let e = try? UserCommand.expand(tmpl, context: c, unknown: .literal) else { continue }
                for shell in ShellRun.shells {
                    for flag in ShellRun.flags(shell) {
                        _ = try ShellRun.run(shell, flag, e, cwd: t.url); ran += 1
                        for k in Self.canaries where t.exists(k) {
                            Issue.record("\(shell) \(flag) \(tmpl.debugDescription) with \(name.debugDescription) created \(k)")
                            try FileManager.default.removeItem(at: t.path(k))
                        }
                    }
                }
            }
        }
        #expect(ran > 100, "ran \(ran)")
    }

    @Test("V16-AC-28 the 32 common templates expand without refusal, and the ones that need no extra tool run with exit 0")
    func common() throws {
        let t = try TempDir.make()
        try t.add("a b.txt", .file("foo")); try t.add("other/x", .file("foo"))
        let c = ExpandContext(cursor: t.url.appendingPathComponent("a b.txt"), marked: [t.url.appendingPathComponent("a b.txt")], folder: t.url,
                              otherFolder: t.url.appendingPathComponent("other"))
        for tmpl in Self.common32 { for m in [UserCommand.UnknownPlaceholder.literal, .error] where m == .literal || !tmpl.contains("%Y") {
            #expect(throws: Never.self, "\(tmpl)") { _ = try UserCommand.expand(tmpl, context: c, unknown: m) } } }
        let run = ["ls -la %s", "du -sh %s", "wc -l %s", "md5sum %s", "chmod 644 %s", "echo %F", "cd %o && ls", "ls %d", "grep -r foo %s", "find %d -name x",
                   "printf '%%s\\n' %s", "date +%Y-%m-%d", "[[ -f %s ]] && echo y", #"for f in %s; do echo "$f"; done"#, "head -n 5 %s", "ls %s | wc -l",
                   "ls -- %s", "test -e %s", "[ -d %d ]", "cp %s %o", "tar czf x.tgz %s"]
        let zsh = ShellRun.shells.filter { $0.hasSuffix("zsh") }
        #expect(!zsh.isEmpty, "zsh is the app's shell and CI installs it")
        for shell in zsh { for tmpl in run {
            let e = try UserCommand.expand(tmpl, context: c, unknown: .literal)
            #expect(try ShellRun.run(shell, "-c", e, cwd: t.url).status == 0, "\(tmpl)")
        } }
        // the explicit evaluators are documented exposure (owner question 16): they expand, and are not asserted further
        for tmpl in Self.evaluators { #expect(throws: Never.self, "\(tmpl)") { _ = try UserCommand.expand(tmpl, context: c, unknown: .literal) } }
    }

    @Test("V16-AC-28 %s keeps the marked paths inside a function and after set/shift (it is an array copy, not \"$@\")")
    func targetsSurviveFunctionsAndShift() throws {
        let t = try TempDir.make()
        try t.add("a b.txt", .file("x")); try t.add("c.txt", .file("x"))
        let m = ["a b.txt", "c.txt"].map { t.url.appendingPathComponent($0) }
        let c = ExpandContext(cursor: m[0], marked: m, folder: t.url)
        let want = m.map(\.path)
        for tmpl in ["f() { printf '%%s\\0' %s; }; f", "set -- a b; printf '%%s\\0' %s", "shift; printf '%%s\\0' %s", "f() { set -- z; printf '%%s\\0' %s; }; f x y"] {
            let e = try UserCommand.expand(tmpl, context: c, unknown: .literal)
            for shell in ShellRun.shells { for flag in ShellRun.flags(shell) {
                #expect(ShellRun.words(try ShellRun.run(shell, flag, e, cwd: t.url).out) == want, "\(shell) \(flag) \(tmpl)")
            } }
        }
    }
}
