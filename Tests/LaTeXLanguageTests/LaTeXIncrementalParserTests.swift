import Foundation
import LaTeXLanguage
import Testing

/// The incremental LaTeX parser must be observationally identical to a fresh
/// parse. These tests pin that invariant, and the fact that an earlier
/// recovery does not switch checkpoint reuse off for the rest of the file.
@Suite struct LaTeXIncrementalParserTests {
    /// Everything a client can observe: node kinds, ranges, display text and
    /// the synthesized repairs. `LaTeXNode` is not `Equatable`, so compare a
    /// flattened description.
    private func signature(_ syntax: LaTeXSyntax) -> [String] {
        syntax.nodes.map { "\($0.kind)|\($0.range)|\($0.display)" }
            + syntax.repairs.map { "repair \($0)" }
    }

    private func fresh(_ source: String) throws -> [String] {
        var parser = try LaTeXParser()
        return signature(parser.parse(source))
    }

    @Test func checkpointsSurviveARecoveryThatDoesNotLookAhead() throws {
        // Line 1 leaves an inline `$` open; the parser repairs it at the line
        // break. The next 300 lines are clean. Before, any recovery disabled
        // every later checkpoint, so an edit on the last line reparsed the
        // whole tail.
        let tail = (0..<300).map { "line \($0) \\emph{x}\n" }.joined()
        let source = "$x\n" + tail
        var parser = try LaTeXParser()
        let first = parser.parse(source)
        #expect(first.repairs == [.insert("$", at: 2)])

        let end = source.utf16.count
        let edited = source + "z"
        let syntax = parser.parse(edited, edit: end..<end, replacementLength: 1)

        #expect(parser.lastParsedRange.lowerBound > end / 2)
        #expect(parser.reusedNodeCount > 0)
        #expect(syntax.repairs == [.insert("$", at: 2)])
        let expected = try fresh(edited)
        #expect(signature(syntax) == expected)
    }

    @Test func anUnmatchedBraceIsNeverCheckpointedPast() throws {
        // `\textbf{` is unmatched on line 1, so it is repaired at the line
        // break. A `}` typed hundreds of lines later pairs with it and turns
        // it into a multi-line group, so the parse of line 1 depends on text
        // far below it. No checkpoint may be taken after that opener.
        let tail = (0..<300).map { "line \($0) \\emph{x}\n" }.joined()
        let source = "\\textbf{open\n" + tail
        var parser = try LaTeXParser()
        #expect(parser.parse(source).repairs == [.insert("}", at: 12)])

        let end = source.utf16.count
        let edited = source + "}"
        let syntax = parser.parse(edited, edit: end..<end, replacementLength: 1)
        #expect(syntax.repairs.isEmpty)
        let expected = try fresh(edited)
        #expect(signature(syntax) == expected)
    }

    @Test func editingBeforeARecoveredRegionStillMatchesAFreshParse() throws {
        let source = "a\n\\textbf{open\nb\nc\n"
        var parser = try LaTeXParser()
        _ = parser.parse(source)
        // Close the group: the repair that was reused must disappear.
        let at = (source as NSString).range(of: "\nb").location
        let edited = (source as NSString).replacingCharacters(
            in: NSRange(location: at, length: 0), with: "}")
        let syntax = parser.parse(edited, edit: at..<at, replacementLength: 1)
        #expect(syntax.repairs.isEmpty)
        let expected = try fresh(edited)
        #expect(signature(syntax) == expected)
    }

    @Test func clearingALargeSourceReleasesTheOutputSlab() throws {
        var parser = try LaTeXParser()
        let source = String(repeating: "line \\emph{text}\n", count: 2000)
        #expect(parser.parse(source).nodes.count > 1000)
        let empty = parser.parse("", edit: 0..<source.utf16.count, replacementLength: 0)
        #expect(empty.nodes.isEmpty)
        #expect(empty.repairs.isEmpty)
        // A small allocator bucket is fine; retaining thousands of old output
        // slots after clearing a document would defeat this allocation change.
        #expect(empty.nodes.capacity < 128)
    }

    @Test func aParserCanBeReusedForUnrelatedText() throws {
        var parser = try LaTeXParser()
        _ = parser.parse("\\textbf{a\n$x^2$\n")
        let other = "plain \\emph{text}\n"
        let reused = signature(parser.parse(other))
        let expected = try fresh(other)
        #expect(reused == expected)
    }

    /// `\begin{x}` and `\end{x}` are single lexer tokens, so typing the final
    /// `}` creates a token that starts three tokens before the edit. The lexer
    /// restarts at the start of the edited line to catch that.
    @Test func typingTheClosingBraceOfAnEnvironmentTokenMatchesAFreshParse() throws {
        let source = "x \\end{abc"
        var parser = try LaTeXParser()
        _ = parser.parse(source)
        let end = source.utf16.count
        let edited = source + "}"
        let syntax = parser.parse(edited, edit: end..<end, replacementLength: 1)
        let expected = try fresh(edited)
        #expect(signature(syntax) == expected)
    }

    @Test func environmentEditsAndTheirInversesMatchFreshRecovery() throws {
        var parser = try LaTeXParser()
        var source = "α\r\n\\begin{align}\r\nx\r\n\\end{"
        _ = parser.parse(source)
        // Paste an unfinished name, type its final brace, backspace, undo
        // the deletion, then undo both the typing and the paste.
        for (removed, inserted) in [(0, "align"), (0, "}"), (1, ""), (0, "}"), (1, ""), (5, "")] {
            let end = source.utf16.count
            let start = end - removed
            source = (source as NSString).replacingCharacters(
                in: NSRange(location: start, length: removed), with: inserted)
            let result = parser.parse(source, edit: start..<end, replacementLength: inserted.utf16.count)
            let expected = try fresh(source)
            #expect(signature(result) == expected)
            if source.hasSuffix(#"\end{align}"#) { #expect(result.repairs.isEmpty) }
        }
    }

    @Test func randomEditsMatchAFreshParse() throws {
        let fragments = [
            "{", "}", "\\begin{align}", "\\end{align}", "\\textbf{", "\\emph{", "\\frac{", "$", "$$", "\\(", "\\)",
            "\\\\", "\n", "\n\n", "x", "ab", "^2",
            "_{i}", "%c\n", "\\alpha", "😀", " ", "~", "--",
        ]
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }

        for round in 0..<40 {
            var source = (0..<(5 + next(12))).map { _ in fragments[next(fragments.count)] }.joined()
            var parser = try LaTeXParser()
            _ = parser.parse(source)

            for step in 0..<60 {
                let length = source.utf16.count
                let lower = next(length + 1)
                let upper = min(length, lower + (next(3) == 0 ? next(6) : 0))
                // Never split a surrogate pair: the editor edits on scalar
                // boundaries of composed text, and so does this test.
                let ns = source as NSString
                guard lower == length || !isLowSurrogate(ns.character(at: lower)),
                      upper == length || !isLowSurrogate(ns.character(at: upper)) else { continue }
                let replacement = next(4) == 0 ? "" : fragments[next(fragments.count)]
                source = ns.replacingCharacters(in: NSRange(location: lower, length: upper - lower),
                                                with: replacement)
                let incremental = parser.parse(source, edit: lower..<upper,
                                               replacementLength: replacement.utf16.count)
                let expected = try fresh(source)
                #expect(signature(incremental) == expected,
                        "round \(round) step \(step): \(source.debugDescription)")
            }
        }
    }

    private func isLowSurrogate(_ unit: unichar) -> Bool { (0xDC00...0xDFFF).contains(unit) }
    @Test func environmentsAndMathReportMissingClosers() throws {
        var parser = try LaTeXParser()
        let source = #"\begin{align}$\alpha"#
        #expect(parser.parse(source).repairs == [.insert("$", at: source.utf16.count),
                                                .insert(#"\end{align}"#, at: source.utf16.count)])
    }
}
