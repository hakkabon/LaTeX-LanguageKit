import LaTeXLanguage
import Testing

struct ParserSuffixScratchTests {
    @Test func lateEOFEditsMatchFreshRecoveryAndKeepEarlierSnapshots() throws {
        let initial = String(repeating: "line \\emph{text}\n", count: 200)
        var source = initial
        var parser = try LaTeXParser()
        let original = parser.parse(source)
        let originalSignature = signature(original)
        // EOF-only tails and recovered openers exercise the first/last relative
        // scratch indices after a large retained parser prefix.
        for suffix in ["{", "}", "\n", "", "$", "x", "\n"] {
            let end = source.utf16.count
            source += suffix
            let result = parser.parse(source, edit: end..<end,
                                      replacementLength: suffix.utf16.count)
            var fresh = try LaTeXParser()
            #expect(signature(result) == signature(fresh.parse(source)))
            #expect(parser.reusedNodeCount > 0)
            #expect(parser.lastParsedRange.lowerBound > initial.utf16.count / 2)
            #expect(signature(original) == originalSignature)
        }
    }

    private func signature(_ syntax: LaTeXSyntax) -> [String] {
        syntax.nodes.map { "\($0.kind)|\($0.range)|\($0.display)" }
            + syntax.repairs.map { "repair \($0)" }
    }
}
