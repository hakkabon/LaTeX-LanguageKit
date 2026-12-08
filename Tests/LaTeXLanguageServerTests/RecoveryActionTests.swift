import Foundation
import Testing
import LaTeXLanguage
import LanguageTooling
@testable import LaTeXLanguageServer

@MainActor
struct RecoveryActionTests {
    private let uri = "file:///tmp/recovery-actions.tex"
    private func call(_ server: LaTeXLanguageServer, _ method: String, _ params: [String: Any], id: Int? = nil) async throws -> [[String: Any]] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        return try await server.process(JSONSerialization.data(withJSONObject: message)).map {
            try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
    }
    private func initialize(_ server: LaTeXLanguageServer, capable: Bool) async throws {
        let capabilities: [String: Any] = capable ? ["workspace": ["workspaceEdit": ["documentChanges": true]],
            "textDocument": ["codeAction": ["codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["quickfix"]]]]]] : [:]
        _ = try await call(server, "initialize", ["capabilities": capabilities], id: 1)
    }
    private func fixes(_ server: LaTeXLanguageServer, source: String) async throws -> [[String: Any]] {
        let end = SourceLineMap(source).position(of: source.utf16.count)
        let point = ["line": end.line, "character": end.character]
        let response = try await call(server, "textDocument/codeAction", ["textDocument": ["uri": uri],
            "range": ["start": point, "end": point], "context": ["diagnostics": []]], id: 3)
        return try #require(response.last?["result"] as? [[String: Any]])
    }
    @Test func repairsMatchTheKitAndAreVersionedAfterEdits() async throws {
        for source in ["😀\\textbf{open", "$x", "\\begin{proof}text", "\\textbf{a {b}"] {
            let server = LaTeXLanguageServer(); try await initialize(server, capable: true)
            _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": uri, "languageId": "latex", "version": 7, "text": source]])
            let actions = try await fixes(server, source: source)
            var parser = try LaTeXParser()
            let kit = LaTeXRecoveryTooling(parser.parse(source))
            #expect(actions.count == kit.recoveryEdits.count)
            for (action, repair) in zip(actions, kit.recoveryEdits) {
                let edit = try #require(action["edit"] as? [String: Any])
                let changes = try #require(edit["documentChanges"] as? [[String: Any]])
                #expect((changes[0]["textDocument"] as? [String: Any])?["version"] as? Int == 7)
                let edits = try #require(changes[0]["edits"] as? [[String: Any]])
                #expect(edits[0]["newText"] as? String == LaTeXRecoveryTooling.recoveryReplacement(for: repair.action))
                #expect((action["diagnostics"] as? [[String: Any]])?[0]["code"] as? String == repair.diagnosticID)
            }
            _ = try await call(server, "textDocument/didChange", ["textDocument": ["uri": uri, "version": 8], "contentChanges": [["text": "complete"]]])
            #expect(try await fixes(server, source: "complete").isEmpty)
        }
    }
    @Test func clientsWithoutVersionedLiteralActionsReceiveNone() async throws {
        let server = LaTeXLanguageServer(); try await initialize(server, capable: false)
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": uri, "languageId": "latex", "version": 1, "text": "$x"]])
        #expect(try await fixes(server, source: "$x").isEmpty)
    }
}
