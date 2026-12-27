import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V16AutomationSourceTests {
    @Test("V16-AC-16 one Logger; every exit of handleAutomation logs an AutomationLog line; privacy .public only with it; fileExists only off main")
    func logger() throws {
        let t = try V15AppSourceTests.text("MainWindow+Automation.swift")
        #expect(t.components(separatedBy: "Logger(").count == 2)
        #expect(t.contains("Logger(subsystem: \"dev.kryhut.KryCommander\", category: \"automation\")"))
        let body = try #require(t.components(separatedBy: "func handleAutomation").dropFirst().first?.components(separatedBy: "nonisolated private static func").first)
        // every return and catch path
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, l) in lines.enumerated() where l.contains("return") || l.contains("catch") { #expect(l.contains("logAutomation(") || lines[i...].prefix(2).contains { $0.contains("logAutomation(") }, "no log on: \(l)") }
        #expect(t.components(separatedBy: "privacy: .public").count - 1 == 2 && t.contains("AutomationLog.line(url: url, outcome: outcome)"))
        for l in t.split(separator: "\n") where l.contains("privacy: .public") { #expect(l.contains("\\(line, privacy: .public)")) }
        #expect(t.components(separatedBy: "fileExists").count == 2)
        let tail = try #require(t.components(separatedBy: "Task.detached").dropFirst().first)
        #expect(t.contains("await Task.detached { Self.pathKind(path) }.value") && tail.contains("pathKind"))
        #expect(!body.contains("fileExists"))
    }
}
