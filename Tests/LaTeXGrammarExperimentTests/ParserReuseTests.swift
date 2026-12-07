import Testing
@testable import LaTeXGrammarExperiment

struct ParserReuseTests {
    @Test func validLocalEditsAvoidParserWorkAndRelocateProtectedSuffixes() throws {
        var engine = try GrammarEngine()
        var previous = ""
        let suffix = "\n\\begin{verbatim}\n$ { % literal\n\\end{verbatim}\n\\url{https://example.org/%$}\nTAIL"
        for (index, prefix) in ["\\textbf{a}", "\\textbf{b}", "😀\\textbf{bb}", "😀\\textbf{cc}"].enumerated() {
            let source = prefix + suffix
            let revision = UInt64(index + 1)
            let actual = engine.parse(source, revision: revision, edit: index == 0 ? nil : edit(from: previous, to: source, revision: revision - 1))
            var baseline = try GrammarEngine(reusesParserState: false)
            #expect(actual.signature == baseline.parse(source, revision: revision, edit: nil).signature)
            #expect(actual.result.status == .accepted)
            if index > 0 {
                #expect(actual.parserMetrics.reusedRules > 0)
                #expect(actual.parserMetrics.reusedTokens > 0)
            }
            previous = source
        }
    }
    @Test func incompleteScopesFallBackAndDoNotSeedStaleRecovery() throws {
        var engine = try GrammarEngine()
        var previous = ""
        for (index, source) in ["\\textbf{a}\nTAIL", "\\textbf{a\nTAIL", "\\textbf{b}\nTAIL"].enumerated() {
            let revision = UInt64(index + 1)
            let output = engine.parse(source, revision: revision, edit: index == 0 ? nil : edit(from: previous, to: source, revision: revision - 1))
            var baseline = try GrammarEngine(reusesParserState: false)
            #expect(output.signature == baseline.parse(source, revision: revision, edit: nil).signature)
            if index == 1 {
                #expect(output.parserMetrics.recoveryFallback)
                #expect(output.parserMetrics.reusedRules == 0)
            }
            if index == 2 { #expect(output.parserMetrics.reusedRules == 0) }
            previous = source
        }
    }
    @Test func semanticConstraintsRerunWhenSyntaxIsReused() throws {
        var engine = try GrammarEngine()
        let source = "\\begin{align}x\\end{wrong}\nTAIL"
        _ = engine.parse(source, revision: 1, edit: nil)
        let again = engine.parse(source, revision: 2, edit: edit(from: source, to: source, revision: 1))
        #expect(again.parserMetrics.reusedRules > 0)
        #expect(again.environmentMismatches.count == 1)
        #expect(again.result.status == .recovered)
        let fixed = source.replacingOccurrences(of: "wrong", with: "align")
        let output = engine.parse(fixed, revision: 3, edit: edit(from: source, to: fixed, revision: 2))
        #expect(output.environmentMismatches.isEmpty)
        #expect(output.result.status == .accepted)
    }
}
