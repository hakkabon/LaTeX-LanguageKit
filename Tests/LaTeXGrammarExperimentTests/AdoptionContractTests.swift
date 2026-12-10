import Foundation
import Testing
@testable import LaTeXGrammarExperiment

struct AdoptionContractTests {
    @Test func displayRecoveryPreservesAnExplicitFollowingParagraphScope() throws {
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] {
            let source = "\(open)x\n+y\n\nTAIL"
            var engine = try GrammarEngine()
            let output = engine.parse(source, revision: 1, edit: nil)
            let edits = try repairs(output)
            #expect(output.result.status == .recovered)
            #expect(output.followingParagraphScopes.isEmpty)
            #expect(edits.map(\.tokenKind) == [close])
            #expect(repairedAccepted(source, edits))
            var paired = try GrammarEngine()
            #expect(paired.parse("\(open)x\n\n+y\(close)\nTAIL", revision: 1, edit: nil).result.status == .accepted)
        }
    }
    @Test func missingEnvironmentEndsAreNamedFromTheirGrammarNodes() throws {
        let source = "\\begin{outer}\\begin{inner}x\nTAIL"
        var engine = try GrammarEngine()
        let output = engine.parse(source, revision: 1, edit: nil)
        let edits = try repairs(output)
        #expect(edits.filter { $0.kind == .insert }.map(\.tokenKind) == ["\\end{inner}", "\\end{outer}"])
        #expect(repairedAccepted(source, edits))
    }
    @Test func closersAreNotInsertedIntoCommentTrivia() throws {
        let source = "Text {literal % { ignored\nTAIL"
        var engine = try GrammarEngine()
        let output = engine.parse(source, revision: 1, edit: nil)
        let edits = try repairs(output)
        #expect(edits.first?.range.location == (source as NSString).range(of: "%").location)
        #expect(repairedAccepted(source, edits))
        #expect(output.followingParagraphScopes.isEmpty)
    }
    @Test func byteRestorationIsNotAnAcceptanceOracleForStrayPunctuation() throws {
        let source = "Text }\nTAIL"
        var engine = try GrammarEngine()
        let output = engine.parse(source, revision: 1, edit: nil)
        let edits = try repairs(output)
        #expect(repairedSource(source, edits: edits) == "Text \nTAIL")
        #expect(repairedAccepted(source, edits))
    }
    @Test func scopeOracleDistinguishesRetainedTextFromEscapedText() throws {
        var engine = try GrammarEngine()
        let output = engine.parse("\\begin{align}TAIL\\end{align}", revision: 1, edit: nil)
        #expect(output.retainsFollowingParagraph)
        #expect(output.followingParagraphScopes == ["environment"])
    }
    @Test func protectedInlineExamplesAndCommandPrefixesRemainLiteral() throws {
        for source in ["\\verb|{ $ %|\nTAIL", "\\verb*+{ $ %+\nTAIL", "\\textbfish{x}\nTAIL", "\\beginning{x} \\ending{y} \\fraction{z}\nTAIL", "\\section*{Title}\nTAIL"] {
            var engine = try GrammarEngine()
            let output = engine.parse(source, revision: 1, edit: nil)
            #expect(output.result.status == .accepted, "\(source)")
            #expect(output.followingParagraphScopes.isEmpty)
        }
    }
    @Test func canonicalUnicodeEditsStillMatchFreshRanges() throws {
        let first = "\\emph{caf\u{e9}}\r\nTAIL"
        let second = "\\emph{cafe\u{301}}\r\nTAIL"
        var engine = try GrammarEngine()
        _ = engine.parse(first, revision: 1, edit: nil)
        let output = engine.parse(second, revision: 2, edit: edit(from: first, to: second, revision: 1))
        var fresh = try GrammarEngine(reusesParserState: false)
        #expect(output.signature == fresh.parse(second, revision: 2, edit: nil).signature)
    }
}

extension AdoptionContractTests {
    @Test func aSingleCRLFIsNotBacktrackedIntoTwoParagraphBreaks() throws {
        var engine = try GrammarEngine()
        let single = engine.parse("$$x\r\n+y$$\r\nTAIL", revision: 1, edit: nil)
        #expect(!single.tokens.contains { $0.kind == "PARAGRAPH" })
        let source = "$$x\r\n+y\r\n\r\nTAIL"
        var fresh = try GrammarEngine()
        let output = fresh.parse(source, revision: 1, edit: nil)
        let edits = try repairs(output)
        #expect(edits.first?.range.location == (source as NSString).range(of: "\r\n\r\n").location)
        #expect(output.followingParagraphScopes.isEmpty)
        #expect(repairedAccepted(source, edits))
    }
}
