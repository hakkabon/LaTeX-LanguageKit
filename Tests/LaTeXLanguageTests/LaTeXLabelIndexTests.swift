import LaTeXLanguage
import Testing

struct LaTeXLabelIndexTests {
    @Test func forwardReferenceRebindsAfterDeclarationRename() throws {
        let source = #"\ref{x} 😀 \label{x}"#
        var parser = try LaTeXParser()
        var index = LaTeXLabelIndex()
        index.update(parser.parse(source), source: source, parser: parser)
        let key = (source.utf16.count - 2)..<(source.utf16.count - 1)
        #expect(index.definition(at: 5) == key)
        let edited = String(source.dropLast(2)) + "y}"
        index.update(parser.parse(edited, edit: key, replacementLength: 1), source: edited, parser: parser)
        #expect(index.definition(at: 5) == nil)
        #expect(index.diagnostics.map(\.message) == ["Unresolved reference ‘x’"])
    }
}
