import Foundation
import XCTest
@testable import LaTeXLanguage

final class CitationTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/citation-project/main.tex").resolvingSymlinksInPath()
    private var bibliography: URL { root.deletingLastPathComponent().appendingPathComponent("refs.bib") }

    func testMultipleKeysOptionsAndSeparateNamespaces() async throws {
        let source = #"\addbibresource[encoding=utf8]{refs.bib} \label{same} \cite*[see {also}][p. 3]{same, second} \nocite{*}"#
        let bib = "😀\n@book{same, title={One}}\n@article{second, title={Two}}"
        let result = try await LaTeXProjectSession().analyze(root: root, source: source, overlays: [bibliography: bib], load: { _ in nil })
        XCTAssertTrue(result.diagnostics.values.flatMap { $0 }.isEmpty, "\(result.diagnostics)")
        for key in ["same", "second"] {
            let position = (source as NSString).range(of: key, options: .backwards).location
            let target = result.definition(in: root, at: position)
            XCTAssertEqual(target?.url, bibliography)
            if let target { XCTAssertEqual((bib as NSString).substring(with: NSRange(target.range)), key) }
        }
        let resource = result.definition(in: root, at: (source as NSString).range(of: "refs.bib").location)
        XCTAssertEqual(resource?.url, bibliography)
    }

    func testOverlayInvalidationAndCacheMatchFreshAnalysis() async throws {
        let source = #"\bibliography{refs} \cite{k}"#
        let session = LaTeXProjectSession()
        let bib = "@book{k, title={One}}"
        let first = try await session.analyze(root: root, source: source, overlays: [bibliography: bib], load: { _ in nil })
        XCTAssertTrue(first.diagnostics.values.flatMap { $0 }.isEmpty)
        let unchanged = try await session.analyze(root: root, source: source, overlays: [bibliography: bib], load: { _ in nil })
        XCTAssertEqual(unchanged.reusedDocuments, 2)
        let changed = "@book{renamed, title={One}}"
        let next = try await session.analyze(root: root, source: source, overlays: [bibliography: changed], load: { _ in nil })
        let fresh = try await LaTeXProjectSession().analyze(root: root, source: source, overlays: [bibliography: changed], load: { _ in nil })
        XCTAssertEqual(next.diagnostics[root]?.map(\.message), ["Unresolved citation ‘k’"])
        XCTAssertEqual(next.diagnostics[root]?.map(\.message), fresh.diagnostics[root]?.map(\.message))
        XCTAssertNil(next.definition(in: root, at: source.utf16.count - 2))
    }

    func testDuplicatesMissingResourcesAndLiteralExamples() async throws {
        let source = #"""
        % \bibliography{missing}
        \begin{verbatim}\cite{ignored}\end{verbatim}
        \bibliography{refs, other, missing}
        \cite{k, unknown}
        """#
        let other = bibliography.deletingLastPathComponent().appendingPathComponent("other.bib")
        let result = try await LaTeXProjectSession().analyze(root: root, source: source,
            overlays: [bibliography: "@book{k,title={X}}", other: "@book{k,title={Y}}"], load: { _ in nil })
        let messages = result.diagnostics[root]?.map(\.message) ?? []
        XCTAssertEqual(messages.count, 3, "\(messages)")
        XCTAssertTrue(messages.contains("Ambiguous citation ‘k’"))
        XCTAssertTrue(messages.contains("Unresolved citation ‘unknown’"))
        XCTAssertEqual(result.diagnostics[bibliography]?.count, 1)
        XCTAssertEqual(result.diagnostics[other]?.count, 1)
    }
}
