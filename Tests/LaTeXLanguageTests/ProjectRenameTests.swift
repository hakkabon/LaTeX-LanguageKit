import Foundation
import Testing
import LaTeXLanguage
import LanguageTooling

struct ProjectRenameTests {
    private let root = URL(fileURLWithPath: "/project/main.tex")
    private let child = URL(fileURLWithPath: "/project/child.tex")
    private let bib = URL(fileURLWithPath: "/project/refs.bib")
    @Test func referencesAndRenameShareLabelAndCitationBindingsAcrossFiles() async throws {
        let source = "\\label{k}\\input{child}\\bibliography{refs}\\ref{k}\\cite{k,k2}"
        let files = [child: "\\ref{k} \\cite{k} \\begin{verbatim}\\ref{k}\\end{verbatim} \\url{\\ref{k}}",
                     bib: "@book{k,title={One}}\n@book{k2,title={Two}}"]
        let analysis = try await LaTeXProjectSession().analyze(root: root, source: source, overlays: files, load: { _ in nil })
        #expect(analysis.isComplete)
        let label = (source as NSString).range(of: "k").location
        #expect(analysis.references(in: root, at: label, includeDeclaration: false).count == 2)
        let labelEdits = try analysis.rename(in: root, at: label, to: "section")
        #expect(labelEdits.changes[.init(bib.absoluteString)] == nil)
        #expect(labelEdits.changes[.init(root.absoluteString)]?.count == 2)
        #expect(labelEdits.changes[.init(child.absoluteString)]?.count == 1)
        let citation = 6 // @book{ ends before its declaration key.
        #expect(analysis.prepareRename(in: bib, at: citation)?.placeholder == "k")
        let citationEdits = try analysis.rename(in: bib, at: citation, to: "book")
        #expect(citationEdits.changes.values.reduce(0) { $0 + $1.count } == 3)
        #expect(citationEdits.changes[.init(bib.absoluteString)]?.first?.replacement == "book")
        let rootRanges = citationEdits.changes[.init(root.absoluteString)] ?? []
        #expect(rootRanges.count == 1)
        #expect(rootRanges[0].range.location == (source as NSString).range(of: "k,k2").location)
    }
    @Test func renameRejectsMissingFilesCollisionsAndNewlyResolvedReferences() async throws {
        for source in ["\\label{k}\\input{missing}", "\\label{k}\\textbf{unfinished", "\\label{k}\\label{next}", "\\label{k}\\ref{next}", "\\label{k}\\label{k}"] {
            let analysis = try await LaTeXProjectSession().analyze(root: root, source: source, overlays: [:], load: { _ in nil })
            #expect(throws: ToolingRenameError.self) { _ = try analysis.rename(in: root, at: 7, to: "next") }
        }
    }
}
