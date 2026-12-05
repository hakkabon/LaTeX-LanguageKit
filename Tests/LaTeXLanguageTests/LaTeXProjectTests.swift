import Foundation
import Testing
@testable import LaTeXLanguage

struct LaTeXProjectTests {
    @Test func changedIncludeMatchesFreshProjectAnalysis() async throws {
        let root = URL(fileURLWithPath: "/tmp/book/main.tex")
        let child = URL(fileURLWithPath: "/tmp/book/chapter.tex")
        let source = "\\input{chapter}\n\\ref{key}"
        let session = LaTeXProjectSession()
        for body in ["\\label{key}", "😀\n\\label{key}", "\\label{new}", "\\label{key}\\label{key}"] {
            let reused = try await session.analyze(root: root, source: source, overlays: [child: body]) { _ in nil }
            let fresh = try await LaTeXProjectSession().analyze(root: root, source: source, overlays: [child: body]) { _ in nil }
            #expect(reused.diagnostics == fresh.diagnostics)
            #expect(reused.definition(in: root, at: source.utf16.count - 2)
                == fresh.definition(in: root, at: source.utf16.count - 2))
        }
    }

    @Test func includeFailuresAndCyclesAreLocatedAtTheirArguments() async throws {
        let root = URL(fileURLWithPath: "/tmp/book/main.tex")
        let child = URL(fileURLWithPath: "/tmp/book/chapter.tex")
        let session = LaTeXProjectSession()
        let missing = try await session.analyze(root: root, source: "\\input{chapter}", overlays: [:]) { _ in nil }
        #expect(missing.diagnostics[root]?.first?.range.location == 7)
        let cycle = try await session.analyze(root: root, source: "\\input{chapter}", overlays: [
            child: "\\input{main}", root: "\\input{chapter}"
        ]) { _ in nil }
        #expect(cycle.diagnostics[child]?.first?.message.contains("cycle") == true)
        let removed = try await session.analyze(root: root, source: "plain", overlays: [:]) { _ in nil }
        #expect(removed.sources.count == 1)
        #expect(removed.diagnostics.isEmpty)
    }
}
