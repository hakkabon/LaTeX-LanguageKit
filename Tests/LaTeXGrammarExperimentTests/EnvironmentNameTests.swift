import Foundation
import Testing
@testable import LaTeXGrammarExperiment

struct EnvironmentNameTests {
    @Test func completeLiteralNamesMatchIncludingCustomAndStarredNames() throws {
        for name in ["align", "align*", "my-custom", "CaseSensitive"] {
            var engine = try GrammarEngine()
            let output = engine.parse("\\begin{\(name)}x\\end{\(name)}\nTAIL", revision: 1, edit: nil)
            #expect(output.result.status == .accepted)
            #expect(output.environmentMismatches.isEmpty)
        }
    }

    @Test func mismatchHasPreciseUTF16RangesAndReplayableRepair() throws {
        let source = "😀\r\n\\begin{align*}x\\end{Align*}\nTAIL"
        var engine = try GrammarEngine()
        let output = engine.parse(source, revision: 1, edit: nil)
        #expect(output.result.status == .recovered)
        let mismatch = try #require(output.environmentMismatches.first)
        #expect(output.environmentMismatches.count == 1)
        let range = (source as NSString).range(of: "Align*")
        #expect(mismatch.closingNameRange.location == range.location)
        #expect(mismatch.closingNameRange.length == range.length)
        #expect(mismatch.diagnostic.range == mismatch.closingNameRange)
        #expect(mismatch.recoveryEdit.diagnosticID == mismatch.diagnostic.id)
        #expect(mismatch.recoveryEdit.cost == 1)
        // The provider exposes one name replacement. The experiment's older
        // schema represents it as a linked delete/insert with total cost one.
        let edits = try repairs(output)
        #expect(edits.count == 2)
        #expect(edits.reduce(0) { $0 + $1.cost } == 1)
        #expect(edits[0].diagnosticIDs == edits[1].diagnosticIDs)
        #expect(!edits[0].diagnosticIDs.isEmpty)
        let corrected = try #require(repairedSource(source, edits: edits))
        #expect(corrected == source.replacingOccurrences(of: "Align*", with: "align*"))
        var fresh = try GrammarEngine()
        #expect(fresh.parse(corrected, revision: 1, edit: nil).result.status == .accepted)
        #expect(output.retainsFollowingParagraph)
    }

    @Test func nestedAndCrossedNamesFollowCSTPairsInSourceOrder() throws {
        for (source, count) in [
            ("\\begin{a}\\begin{b}x\\end{b}\\end{a}", 0),
            ("\\begin{a}\\begin{b}x\\end{c}\\end{a}", 1),
            ("\\begin{a}\\begin{b}x\\end{a}\\end{b}", 2)
        ] {
            var engine = try GrammarEngine()
            let output = engine.parse(source, revision: 1, edit: nil)
            #expect(output.environmentMismatches.count == count)
            let positions = output.environmentMismatches.map { $0.closingNameRange.location }
            #expect(positions == positions.sorted())
            var fresh = try GrammarEngine()
            #expect(fresh.parse(try #require(repairedSource(source, edits: try repairs(output))), revision: 1, edit: nil).result.status == .accepted)
        }
    }

    @Test func unfinishedAndNonliteralNamesDoNotInventSemanticCorrections() throws {
        for source in ["\\begin{align}x\\end{wrong", "\\begin{two words}x\\end{other}",
                       "\\begin{\\macro}x\\end{other}", "% \\begin{a}\\end{b}\nTAIL"] {
            var engine = try GrammarEngine()
            #expect(engine.parse(source, revision: 1, edit: nil).environmentMismatches.isEmpty)
        }
    }

    @Test func nameEditsAgreeWithFreshParsingAndClearStaleDiagnostics() throws {
        let texts = ["\\begin{align}x\\end{align}\nTAIL", "\\begin{align}x\\end{algin}\nTAIL",
                     "\\begin{align}x\\end{algin\nTAIL", "\\begin{align}x\\end{algin}\nTAIL",
                     "\\begin{align}x\\end{align}\nTAIL"]
        var engine = try GrammarEngine()
        var previous = ""
        for (index, source) in texts.enumerated() {
            let revision = UInt64(index + 1)
            let output = engine.parse(source, revision: revision,
                                      edit: index == 0 ? nil : edit(from: previous, to: source, revision: revision))
            var fresh = try GrammarEngine()
            #expect(output.signature == fresh.parse(source, revision: revision, edit: nil).signature)
            if index == 0 || index == texts.count - 1 { #expect(output.result.diagnostics.isEmpty) }
            previous = source
        }
    }
}
