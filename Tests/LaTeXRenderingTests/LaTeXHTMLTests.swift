import Foundation
import LaTeXLanguage
import Testing
@testable import LaTeXRendering

@Suite("LaTeXHTML")
struct LaTeXHTMLTests {

    @Test func mathSymbolsAndScripts() {
        let html = LaTeXHTML.render("Let $\\alpha^2$.")
        #expect(html.contains("<msup>"))
    }

    @Test func braceScripts() {
        let html = LaTeXHTML.render("$\\sum_{i=1}^{n} x_i$")
        #expect(html.contains("<msubsup>"))
        #expect(html.contains("<msub>"))
    }

    @Test func commentsAreStripped() {
        let html = LaTeXHTML.render("visible % hidden")
        #expect(html.contains("visible"))
        #expect(!html.contains("hidden"))
    }

    @Test func sourceIsEscaped() {
        let html = LaTeXHTML.render("<script>alert(1)</script>")
        #expect(html.contains("&lt;script&gt;"))
        #expect(!html.contains("<script>"))
    }

    @Test func sectionsAndTextStyles() {
        let html = LaTeXHTML.render("\\section{Intro}\nSome \\textbf{bold} text.")
        #expect(html.contains("<h2>Intro</h2>"))
        #expect(html.contains("<strong>bold</strong>"))
    }

    @Test func onlyTheDocumentBodyIsShown() {
        let html = LaTeXHTML.render("\\documentclass{article}\n\\begin{document}\nHello\n\\end{document}")
        #expect(html.contains("Hello"))
        #expect(!html.contains("documentclass"))
    }
}

@Suite struct RenderingRecoveryTests {
    @Test func nestedStylesAndRecoveredFractionsRenderWithoutAPageShell() {
        let html = LaTeXHTML.render(#"\textbf{a {b} \emph{c}} $\frac{a}{b"#)
        #expect(html.contains("<strong>a b <em>c</em></strong>"))
        #expect(html.contains("<mfrac>"))
        #expect(!html.contains("<html"))
        #expect(!html.contains("<script"))
    }

    @Test func failedMathStaysEscapedAndLiteral() {
        let html = LaTeXHTML.render(#"$\notARealCommand{<script>alert(1)</script>}$"#)
        #expect(html.contains("<mtext>"))
        #expect(html.contains("&lt;script&gt;"))
        #expect(!html.contains("<script>"))
    }

    @Test func formulaSlicesKeepSourceCoordinatesAndDisplayMode() throws {
        let source = #"😀 prose $x^2$ then \[\frac{a}{b}\]"#
        var parser = try LaTeXParser()
        let syntax = parser.parse(source)
        let first = try #require(syntax.nodes.firstIndex { if case .open("math") = $0.kind { return true }; return false })
        let formulas = LaTeXMath.formulas(syntax.nodes[first...], source: source as NSString)
        #expect(formulas.count == 2)
        #expect(formulas[0].nodes.lowerBound == first)
        #expect((source as NSString).substring(with: NSRange(formulas[0].range)) == "$x^2$")
        #expect(formulas[0].html.contains("<msup>"))
        #expect(formulas[1].html.contains("display=\"block\""))
        #expect(formulas[1].html.contains("<mfrac>"))
    }

    @Test func incrementalSyntaxAndFreshRenderingAgreeThroughRecovery() throws {
        var parser = try LaTeXParser()
        var source = #"😀 \section{Intro} \textbf{bold} $\frac{a}{b}$"#
        _ = parser.parse(source)
        for replacement in ["b", "{b", "{b}", "", "😀", "<tag>", "text"] {
            let ns = source as NSString
            let range = ns.range(of: "Intro")
            let edit = range.location == NSNotFound ? NSRange(location: ns.length, length: 0) : range
            source = ns.replacingCharacters(in: edit, with: replacement)
            let syntax = parser.parse(source, edit: edit.location..<(edit.location + edit.length),
                                      replacementLength: replacement.utf16.count)
            #expect(LaTeXHTML.render(source, syntax: syntax) == LaTeXHTML.render(source))
        }
    }
}
