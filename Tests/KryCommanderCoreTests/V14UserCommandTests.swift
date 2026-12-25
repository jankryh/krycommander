import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14UserCommandTests {
    static let nasty = ["a b.txt", "it's.txt", "say \"hi\".txt", "$HOME.txt", "`id`.txt", "semi;colon.txt", "pipe|amp&.txt",
                        "$(touch PWNED).txt", "back\\slash.txt", "-rf", "--help", "line1\nline2.txt", "žluťoučký kůň 🐎.txt",
                        "e\u{0301}.txt", "\u{00E9}.txt", "100%s%f%%.txt", "%F", "*?[x].txt", "~", "#c", "!bang"]

    /// Runs `script` with a real shell in `cwd`; returns stdout bytes.
    static func run(_ shell: String, _ script: String, cwd: URL) throws -> (out: Data, status: Int32) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: shell); p.arguments = ["-c", script]; p.currentDirectoryURL = cwd
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run()
        let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (d, p.terminationStatus)
    }
    static var shells: [String] { ["/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/zsh"].filter { FileManager.default.isExecutableFile(atPath: $0) } }

    func ctx(_ names: [String], in t: TempDir, cursor: String? = nil, marked: [String] = [], other: String = "other dir") throws -> ExpandContext {
        ExpandContext(cursor: (cursor ?? names.first).map { t.url.appendingPathComponent($0) },
                      marked: marked.map { t.url.appendingPathComponent($0) }, folder: t.url,
                      otherFolder: t.url.appendingPathComponent(other))
    }

    @Test("V14-AC-22 every placeholder expands to single-quoted words that real shells print back unchanged; no file name is ever executed")
    func quoting() throws {
        let t = try TempDir.make()   // Swift String equality is canonical: NFC and NFD names need a loop, not a dictionary
        for n in Self.nasty { try t.add(n, .file("x")) }
        #expect(!Self.shells.isEmpty)
        for shell in Self.shells {
            for name in Self.nasty {
                let c = try ctx(Self.nasty, in: t, cursor: name, marked: [name, "a b.txt"])
                let script = try UserCommand.expand("printf '%%s\\0' %f %F %s %d %o", context: c)
                let r = try Self.run(shell, script, cwd: t.url)
                let got = r.out.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
                let path = t.url.appendingPathComponent(name).path, other = t.url.appendingPathComponent("other dir").path
                #expect(got == [path, name, path, t.url.appendingPathComponent("a b.txt").path, t.url.path, other], "\(shell) \(name.debugDescription): \(got)")
            }
            #expect(!t.exists("PWNED"), "\(shell): a file name was executed")
        }
    }

    @Test("V14-AC-22 unicode: NFC and NFD names stay byte-identical through the quoting")
    func unicodeForms() throws {
        let nfc = "\u{00E9}", nfd = "e\u{0301}"
        for s in [nfc, nfd] {
            let u = URL(fileURLWithPath: "/tmp/\(s)")
            let q = try UserCommand.expand("%F", context: ExpandContext(cursor: u, folder: u))
            #expect(q.utf8.elementsEqual(("'" + s + "'").utf8))
        }
    }

    @Test("V14-AC-22 placeholders come only from the template: a % inside a file name is never expanded again")
    func noDoubleExpansion() throws {
        let u = URL(fileURLWithPath: "/tmp/100%s%f%%x%d")
        let out = try UserCommand.expand("echo %f %F %%", context: ExpandContext(cursor: u, marked: [u], folder: URL(fileURLWithPath: "/work")))
        #expect(out == "echo '/tmp/100%s%f%%x%d' '100%s%f%%x%d' %")
        #expect(try UserCommand.expand("%s", context: ExpandContext(cursor: u, marked: [u, u], folder: u)) == "'/tmp/100%s%f%%x%d' '/tmp/100%s%f%%x%d'")
    }

    @Test("V14-AC-22 %s: three marks → three words, none → the cursor item; no usable target and unknown placeholders are errors")
    func targets() throws {
        let f = URL(fileURLWithPath: "/w")
        let a = URL(fileURLWithPath: "/w/a"), b = URL(fileURLWithPath: "/w/b c"), c = URL(fileURLWithPath: "/w/d")
        #expect(try UserCommand.expand("ls %s", context: ExpandContext(cursor: a, marked: [a, b, c], folder: f)) == "ls '/w/a' '/w/b c' '/w/d'")
        #expect(try UserCommand.expand("ls %s", context: ExpandContext(cursor: b, folder: f)) == "ls '/w/b c'")
        let none = ExpandContext(cursor: nil, folder: f), dots = ExpandContext(cursor: URL(fileURLWithPath: "/w/.."), folder: f)
        for tok in ["%f", "%F", "%s"] {
            for cx in [none, dots] {
                #expect(throws: CoreError.noTarget(tok)) { try UserCommand.expand("x \(tok)", context: cx) }
            }
        }
        #expect(try UserCommand.expand("pwd %d", context: none) == "pwd '/w'", "%d needs no cursor")
        #expect(throws: CoreError.noTarget("%o")) { try UserCommand.expand("%o", context: none) }
        #expect(throws: CoreError.invalidPlaceholder("%x@6")) { try UserCommand.expand("ab %f%x", context: ExpandContext(cursor: a, folder: f)) }
        #expect(throws: CoreError.invalidPlaceholder("%@4")) { try UserCommand.expand("ab %", context: none) }
    }

    @Test("V14-AC-23 argv, Terminal script, output buffer, runner job states")
    func running() async throws {
        #expect(UserCommand.argv("ls 'a b'") == ["/bin/zsh", "-lc", "ls 'a b'"])
        #expect(try UserCommand.terminalScript("ls", cwd: URL(fileURLWithPath: "/tmp/it's")) == "#!/bin/bash\ncd '/tmp/it'\\''s' || exit 1\nls\n")
        #expect(throws: CoreError.self) { try UserCommand.terminalScript("ls", cwd: URL(fileURLWithPath: "/tmp/a\nb")) }
        let b = OutputBuffer(limit: 10)
        b.append(Data("12345".utf8)); b.append(Data("6789012345".utf8)); b.append(Data("x".utf8))
        #expect(b.isTruncated && b.text(notice: "[cut]") == "1234567890[cut]")
        let small = OutputBuffer(limit: 10); small.append(Data("abc".utf8))
        #expect(!small.isTruncated && small.text() == "abc")
        #expect(OutputBuffer.limit == 1_048_576)

        // fake runner through the real queue: completed with the exit status, and cancelled on cancel
        final class Box: @unchecked Sendable { let l = NSLock(); var r: UserCommandResult?; func set(_ x: UserCommandResult) { l.withLock { r = x } } }
        let q = JobQueue(), box = Box()
        let id = await q.enqueue(.userCommand(["x"], cwd: URL(fileURLWithPath: "/tmp"), title: "t", run: { argv, cwd, sink in
            sink(Data("hello".utf8)); #expect(argv == ["x"] && cwd.path == "/tmp"); return 3 }, report: { box.set($0) }))
        await q.waitUntilIdle()
        #expect(await q.finished.first { $0.id == id }?.state == .completed && box.r == UserCommandResult(exitStatus: 3, output: "hello", truncated: false))
        let started = Latch(), box2 = Box()
        let id2 = await q.enqueue(.userCommand(["sleep"], cwd: URL(fileURLWithPath: "/tmp"), title: "s", run: { _, _, _ in
            await started.release()
            while !Task.isCancelled { await Task.yield() }
            return 143 }, report: { box2.set($0) }))
        await started.wait(); await q.cancel(id2); await q.waitUntilIdle()
        #expect(await q.finished.first { $0.id == id2 }?.state == .cancelled && box2.r?.exitStatus == 143)
    }

    @Test("V14-AC-24 user commands follow the built-ins, keep their literal name, slug is unique, and can be matched, dispatched and bound")
    func registry() throws {
        let a = UserCommand(name: "Make Backup!", template: "cp %f %f.bak"), b = UserCommand(name: "make backup", template: "x")
        let d = UserCommand(name: "Copy", template: "x"), e = UserCommand(name: "***", template: "x")
        let r = CommandRegistry(user: [a, b, d, e])
        #expect(Array(r.commands.prefix(CommandRegistry.all.count)) == CommandRegistry.all)
        let users = Array(r.commands.suffix(4))
        #expect(users.map(\.id) == [a.commandID, b.commandID, d.commandID, e.commandID] && a.commandID.hasPrefix("user."))
        #expect(users.map(\.title) == ["Make Backup!", "make backup", "Copy", "***"])
        #expect(users.map(\.slash) == ["make-backup", "make-backup2", "copy2", "command"])
        #expect(Set(r.commands.map(\.slash)).count == r.commands.count && Set(r.commands.map(\.id)).count == r.commands.count)
        #expect(r.match("backup", title: { _ in "zzz" }).map(\.id).prefix(2) == [a.commandID, b.commandID])
        #expect(r.spec(slash: "make-backup")?.id == a.commandID && r.spec(id: d.commandID)?.title == "Copy" && r.spec(slash: "copy")?.id == "copy")
        var m = ShortcutMap(registry: r.commands)
        #expect(m.assign(KeyChord.parse("⌥⌘B")!, to: a.commandID) == .ok && m.command(for: KeyChord.parse("⌥⌘B")!) == a.commandID)
        #expect(CommandRegistry().match("", title: { _ in "" }).count == CommandRegistry.all.count)
    }
}
