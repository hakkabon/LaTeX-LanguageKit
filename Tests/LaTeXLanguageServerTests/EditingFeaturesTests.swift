import Foundation
import Testing
import LaTeXLanguage
import LanguageTooling
import IncrementalParsing
@testable import LaTeXLanguageServer

@MainActor
struct EditingFeaturesTests {
    private func call(_ server: LaTeXLanguageServer, _ method: String, _ params: [String: Any] = [:], id: Int? = 1) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { request["id"] = id }
        let result = await server.process(try JSONSerialization.data(withJSONObject: request))
        return try result.last.map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) } ?? [:]
    }
    @Test func completionAndHoverUseProjectKeysAndUnsavedBibliography() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex"), child = folder.appendingPathComponent("chapter.tex"), bib = folder.appendingPathComponent("refs.bib")
        try "\\label{intro}".write(to: child, atomically: true, encoding: .utf8)
        try "@book{old,title={Disk}}".write(to: bib, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        let initialized = try await call(server, "initialize")
        #expect(((initialized["result"] as? [String: Any])?["capabilities"] as? [String: Any])?["hoverProvider"] as? Bool == true)
        let source = "\\input{chapter}\\bibliography{refs}\r\n😀 \\ref{int}\r\n\\cite{ne}\r\n\\ref{intro}"
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": root.absoluteString, "languageId": "latex", "version": 1, "text": source]], id: nil)
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": bib.absoluteString, "languageId": "bibtex", "version": 1, "text": "@book{new,title={Buffer}}"]], id: nil)
        let params: [String: Any] = ["textDocument": ["uri": root.absoluteString], "position": ["line": 1, "character": 11]]
        let completion = try await call(server, "textDocument/completion", params)
        let items = try #require((completion["result"] as? [String: Any])?["items"] as? [[String: Any]])
        #expect(items.map { $0["label"] as? String } == ["intro"])
        let edit = try #require(items[0]["textEdit"] as? [String: Any])
        #expect(((edit["range"] as? [String: Any])?["start"] as? [String: Int]) == ["line": 1, "character": 8])
        let citation = try await call(server, "textDocument/completion", ["textDocument": ["uri": root.absoluteString], "position": ["line": 2, "character": 8]])
        #expect(((citation["result"] as? [String: Any])?["items"] as? [[String: Any]])?.first?["label"] as? String == "new")
        let hover = try await call(server, "textDocument/hover", ["textDocument": ["uri": root.absoluteString], "position": ["line": 3, "character": 6]])
        let hoverText = ((hover["result"] as? [String: Any])?["contents"] as? [String: String])?["value"] ?? ""
        #expect(hoverText.contains("chapter.tex"))
        let semantic = try await call(server, "textDocument/semanticTokens/full", ["textDocument": ["uri": root.absoluteString]])
        #expect(semantic["error"] == nil)
        #expect(((semantic["result"] as? [String: Any])?["data"] as? [Int])?.isEmpty == false)
        let bibTokens = try await call(server, "textDocument/semanticTokens/full", ["textDocument": ["uri": bib.absoluteString]])
        #expect((bibTokens["result"] as? [String: Any])?["data"] as? [Int] == [0,6,3,5,1])
        _ = try await call(server, "textDocument/didClose", ["textDocument": ["uri": root.absoluteString]], id: nil)
        let closed = try await call(server, "textDocument/hover", params)
        #expect((closed["error"] as? [String: Any])?["code"] as? Int == -32602)
    }
    @Test func controlWordEditsPreserveBackslashAndProtectedExamplesHaveNoCompletions() throws {
        for (source, offset, expected) in [
            ("😀 \\sec", 7, true), ("% \\sec", 6, false), ("\\verb|\\sec|", 10, false),
            ("\\begin{verbatim}\n\\sec\n\\end{verbatim}", 21, false)] {
            var parser = try LaTeXParser()
            let features = LaTeXEditingFeatures(source: source, syntax: parser.parse(source))
            let items = features.completions(at: offset, labels: [], citations: [])
            #expect(items.contains { $0.label == "\\section" } == expected)
            if expected { #expect(items.first?.replacementRange?.start.character == 3) }
        }
        var prefixParser = try LaTeXParser()
        let prefixSource = "\\verbatimish"
        let prefix = LaTeXEditingFeatures(source: prefixSource, syntax: prefixParser.parse(prefixSource))
        #expect(prefix.semanticTokens.first?.classification == "keyword")
        var parser = try LaTeXParser()
        let source = "\\cite{one, ne, three}"
        let features = LaTeXEditingFeatures(source: source, syntax: parser.parse(source))
        let items = features.completions(at: 13, labels: [], citations: ["new"])
        #expect(items.first?.replacementRange == .init(start: .init(line: 0, character: 11), end: .init(line: 0, character: 13)))
    }
    @Test func semanticResultChangesAfterEditsAndCommentsStayComments() async throws {
        let server = LaTeXLanguageServer(), uri = "file:///tmp/lsp-editing-features.tex"
        _ = try await call(server, "initialize")
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": uri, "languageId": "latex", "version": 1, "text": "% \\alpha\n\\label{a}\\ref{a}"]], id: nil)
        let one = try await call(server, "textDocument/semanticTokens/full", ["textDocument": ["uri": uri]])
        let tokens = try #require((one["result"] as? [String: Any])?["data"] as? [Int])
        #expect(Array(tokens.prefix(5)) == [0,0,8,3,0])
        _ = try await call(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 2], "contentChanges": [["text": "\\alpha"]]], id: nil)
        let two = try await call(server, "textDocument/semanticTokens/full", ["textDocument": ["uri": uri]])
        #expect((two["result"] as? [String: Any])?["resultId"] as? String != (one["result"] as? [String: Any])?["resultId"] as? String)
        #expect((two["result"] as? [String: Any])?["data"] as? [Int] == [0,0,6,0,0])
    }
}
