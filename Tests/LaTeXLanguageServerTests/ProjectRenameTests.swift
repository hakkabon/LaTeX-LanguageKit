import Foundation
import Testing
@testable import LaTeXLanguageServer

@MainActor
struct ProjectRenameWireTests {
    private func call(_ server: LaTeXLanguageServer, _ method: String, _ params: [String: Any], id: Int? = nil) async throws -> [[String: Any]] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        return try await server.process(JSONSerialization.data(withJSONObject: message)).map {
            try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
    }
    private func open(_ server: LaTeXLanguageServer, _ url: URL, _ text: String) async throws {
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": url.absoluteString, "version": 5, "languageId": "latex", "text": text]])
    }
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private var capabilities: [String: Any] { ["workspace": ["workspaceEdit": ["documentChanges": true]]] }
    @Test func returnsVersionedOpenBufferAndNullVersionClosedFileEditsWithoutWriting() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex"), child = folder.appendingPathComponent("child.tex"), bib = folder.appendingPathComponent("refs.bib")
        let source = "😀\\input{child}\\bibliography{refs}\\cite{k,k2}"
        try "\\cite{k}".write(to: child, atomically: true, encoding: .utf8)
        try "@book{k,title={One}}\n@book{k2,title={Two}}".write(to: bib, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        _ = try await call(server, "initialize", ["capabilities": capabilities], id: 1)
        try await open(server, root, source)
        let point = ["line": 0, "character": (source as NSString).range(of: "k,k2").location]
        let refs = try await call(server, "textDocument/references", ["textDocument": ["uri": root.absoluteString],
            "position": point, "context": ["includeDeclaration": false]], id: 2)
        #expect((refs.last?["result"] as? [Any])?.count == 2)
        let renamed = try await call(server, "textDocument/rename", ["textDocument": ["uri": root.absoluteString],
            "position": point, "newName": "book"], id: 3)
        let result = try #require(renamed.last?["result"] as? [String: Any])
        let edits = try #require(result["documentChanges"] as? [[String: Any]])
        #expect(edits.count == 3)
        for edit in edits {
            let document = try #require(edit["textDocument"] as? [String: Any])
            if document["uri"] as? String == root.absoluteString { #expect(document["version"] as? Int == 5) }
            else { #expect(document["version"] is NSNull) }
        }
        #expect(try String(contentsOf: child, encoding: .utf8) == "\\cite{k}")
        #expect(try String(contentsOf: bib, encoding: .utf8).hasPrefix("@book{k,"))
        let split = try await call(server, "textDocument/prepareRename", ["textDocument": ["uri": root.absoluteString],
            "position": ["line": 0, "character": 1]], id: 4)
        #expect((split.last?["error"] as? [String: Any])?["code"] as? Int == -32602)
    }
    @Test func refusesConflictingBindingsInOverlappingOpenProjects() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let child = folder.appendingPathComponent("child.tex")
        try "\\ref{k}".write(to: child, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        _ = try await call(server, "initialize", ["capabilities": capabilities], id: 1)
        try await open(server, folder.appendingPathComponent("a.tex"), "\\label{k}\\input{child}")
        try await open(server, folder.appendingPathComponent("b.tex"), "\\label{k}\\input{child}")
        try await open(server, child, "\\ref{k}")
        let result = try await call(server, "textDocument/rename", ["textDocument": ["uri": child.absoluteString],
            "position": ["line": 0, "character": 6], "newName": "next"], id: 2)
        #expect((result.last?["error"] as? [String: Any])?["code"] as? Int == -32803)
    }
}

extension ProjectRenameWireTests {
    @Test func canonicallyEquivalentEditsRefreshExactUTF16Ranges() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("unicode.tex")
        let before = "\u{00E9} \\label{k}\\ref{k}"
        let after = "e\u{0301} \\label{k}\\ref{k}"
        #expect(before == after) // Swift equality deliberately normalizes these.
        #expect(before.utf16.count != after.utf16.count)
        let server = LaTeXLanguageServer()
        _ = try await call(server, "initialize", ["capabilities": capabilities], id: 1)
        try await open(server, url, before)
        _ = try await call(server, "textDocument/didChange", ["textDocument": ["uri": url.absoluteString, "version": 6], "contentChanges": [["text": after]]])
        let offset = (after as NSString).range(of: "k", options: .backwards).location
        let response = try await call(server, "textDocument/prepareRename", ["textDocument": ["uri": url.absoluteString],
            "position": ["line": 0, "character": offset]], id: 2)
        let result = try #require(response.last?["result"] as? [String: Any])
        let range = try #require(result["range"] as? [String: Any])
        #expect((range["start"] as? [String: Int])?["character"] == offset)
    }
}
