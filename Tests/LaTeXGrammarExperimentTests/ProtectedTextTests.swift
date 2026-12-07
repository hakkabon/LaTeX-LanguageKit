import Foundation
import Testing
@testable import LaTeXGrammarExperiment

struct ProtectedTextTests {
    @Test func verbatimBodiesAreOpaqueAndEndOnlyAtTheirExactMarker() throws {
        for name in ["verbatim", "verbatim*"] {
            let source = "\\begin{\(name)}\n{ $ % \\begin{wrong} \\end{other}\n😀\\textbf{\n\\end{\(name)}\nTAIL"
            var engine = try GrammarEngine()
            let output = engine.parse(source, revision: 1, edit: nil)
            #expect(output.result.status == .accepted)
            #expect(output.result.diagnostics.isEmpty)
            #expect(output.environmentMismatches.isEmpty)
            #expect(output.tokens.filter { $0.kind.hasSuffix("_BODY") }.count == 1)
            #expect(output.retainsFollowingParagraph)
        }
    }

    @Test func missingVerbatimEndProtectsThroughEOFAndOffersExactCloser() throws {
        for name in ["verbatim", "verbatim*"] {
            let source = "\\begin{\(name)}\n$ { % \\end{wrong}\nTAIL"
            var engine = try GrammarEngine()
            let output = engine.parse(source, revision: 1, edit: nil)
            #expect(output.result.status == .recovered)
            #expect(output.environmentMismatches.isEmpty)
            let edits = try repairs(output)
            #expect(edits.count == 1)
            #expect(edits.first?.tokenKind == "\\end{\(name)}")
            #expect(edits.first?.range.location == source.utf16.count)
            let repaired = try #require(repairedSource(source, edits: edits))
            var fresh = try GrammarEngine()
            #expect(fresh.parse(repaired, revision: 1, edit: nil).result.status == .accepted)
        }
    }

    @Test func urlsProtectCommentsCommandsAndEscapedBraces() throws {
        for source in [#"\url{https://example.org/a%20?q=$x&b=\alpha}"#,
                       #"\url{a\}b\{c}"#,
                       #"\textbf{\url{https://example.org/%$}}"#] {
            var engine = try GrammarEngine()
            let output = engine.parse(source + "\nTAIL", revision: 1, edit: nil)
            #expect(output.result.status == .accepted)
            #expect(output.result.diagnostics.isEmpty)
            #expect(output.tokens.contains { $0.kind == "URL" })
        }
        var engine = try GrammarEngine()
        #expect(!engine.parse(#"\urlish{x}"#, revision: 1, edit: nil).tokens.contains { $0.kind == "URL" })
    }

    @Test func unfinishedURLRepairsAtLineBreakWithoutEatingFollowingProse() throws {
        let source = "😀\\url{https://example.org/%$\r\nTAIL"
        var engine = try GrammarEngine()
        let output = engine.parse(source, revision: 1, edit: nil)
        #expect(output.result.status == .recovered)
        #expect(output.retainsFollowingParagraph)
        #expect(repairedSource(source, edits: try repairs(output)) == source.replacingOccurrences(of: "\r\n", with: "}\r\n"))
    }

    @Test func editsInsideMultilineTokensAndClosingMarkersMatchFreshParsing() throws {
        let initial = "prefix\n\\begin{verbatim}\n{ $ %\nraw text\n\\end{verbatim}\nTAIL"
        let samples = [initial,
                       initial.replacingOccurrences(of: "raw text", with: "😀\\end{wrong}"),
                       initial.replacingOccurrences(of: "\\end{verbatim}", with: "\\end{verbati}"),
                       initial.replacingOccurrences(of: "\\begin{verbatim}", with: "\\begin{other}"), initial,
                       "\\url{a%$}\nTAIL", "\\url{a%$\nTAIL", "\\url{a%$}\nTAIL"]
        var engine = try GrammarEngine()
        var previous = ""
        for (index, source) in samples.enumerated() {
            let revision = UInt64(index + 1)
            let output = engine.parse(source, revision: revision,
                                      edit: index == 0 ? nil : edit(from: previous, to: source, revision: revision))
            var fresh = try GrammarEngine()
            #expect(output.signature == fresh.parse(source, revision: revision, edit: nil).signature)
            previous = source
        }
    }
}
