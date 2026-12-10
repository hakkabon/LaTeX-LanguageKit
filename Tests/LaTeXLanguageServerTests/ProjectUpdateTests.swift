import Foundation
import Testing
@testable import LaTeXLanguageServer

@MainActor
struct ProjectUpdateTests {
    private func call(_ server: LaTeXLanguageServer, _ method: String, _ params: [String: Any] = [:], id: Int? = nil) async throws -> [[String: Any]] {
        var request: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { request["id"] = id }
        return try await server.process(JSONSerialization.data(withJSONObject: request)).map {
            try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
    }
    private func uri(_ url: URL) -> [String: String] { ["uri": url.absoluteString] }
    private func published(_ messages: [[String: Any]], for url: URL) -> [String: Any]? {
        messages.compactMap { $0["params"] as? [String: Any] }.first { $0["uri"] as? String == url.absoluteString }
    }
    @Test func watcherUpdatesOnlyTheContainingProjectAndPublishesOnlyChangedProblems() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.tex"), b = folder.appendingPathComponent("b.tex")
        let x = folder.appendingPathComponent("x.tex"), y = folder.appendingPathComponent("y.tex")
        try "\\label{k}".write(to: x, atomically: true, encoding: .utf8)
        try "\\label{k}".write(to: y, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        _ = try await call(server, "initialize", ["initializationOptions": ["fileChangeNotifications": true]], id: 1)
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": a.absoluteString, "languageId": "latex", "version": 1, "text": "\\input{x}\\ref{k}"]])
        let opened = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": b.absoluteString, "languageId": "latex", "version": 1, "text": "\\input{y}\\ref{k}"]])
        #expect(published(opened, for: a) == nil)
        #expect(Set(await server.lastProjectUpdates.keys) == [b])
        try "\\label{new}".write(to: x, atomically: true, encoding: .utf8)
        let updated = try await call(server, "workspace/didChangeWatchedFiles", ["changes": [["uri": x.absoluteString, "type": 2]]])
        let work = await server.lastProjectUpdates
        #expect(Set(work.keys) == [a])
        #expect(work[a]?.loadedFiles == [x])
        #expect(work[a]?.reparsedDocuments == [x])
        #expect(work[a]?.reboundDocuments == [a, x])
        #expect(published(updated, for: b) == nil && published(updated, for: y) == nil)
        let issues = try #require(published(updated, for: a)?["diagnostics"] as? [[String: Any]])
        #expect(issues.first?["message"] as? String == "Unresolved reference ‘k’")
        #expect(published(updated, for: a)?["version"] as? Int == 1)
        #expect(try await call(server, "workspace/didChangeWatchedFiles", ["changes": []]).isEmpty)
        #expect(await server.lastProjectUpdates.isEmpty)
        // A query without a complete watcher batch still rescans closed files.
        try "\\label{new}".write(to: y, atomically: true, encoding: .utf8)
        let query = try await call(server, "textDocument/definition", ["textDocument": uri(b), "position": ["line": 0, "character": 14]], id: 2)
        #expect(query.last?["result"] is NSNull)
        #expect(published(query, for: b) != nil)
    }
    @Test func clientsWithoutACompleteWatcherFeedStillSeeUnannouncedDiskEdits() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex"), child = folder.appendingPathComponent("child.tex")
        try "\\label{k}".write(to: child, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        _ = try await call(server, "initialize", id: 1)
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": root.absoluteString, "languageId": "latex", "version": 1, "text": "\\input{child}\\ref{k}"]])
        try "\\label{different}".write(to: child, atomically: true, encoding: .utf8)
        let edited = try await call(server, "textDocument/didChange", ["textDocument": ["uri": root.absoluteString, "version": 2], "contentChanges": [["text": "\\input{child}\\ref{k} prose"]]])
        let diagnostics = try #require(published(edited, for: root)?["diagnostics"] as? [[String: Any]])
        #expect(diagnostics.first?["message"] as? String == "Unresolved reference ‘k’")
        #expect(await server.lastProjectUpdates[root]?.loadedFiles == [child])
    }
    @Test func retargetingAnIncludeSymlinkInvalidatesItsLiteralEdge() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex"), link = folder.appendingPathComponent("alias.tex")
        let first = folder.appendingPathComponent("first.tex"), second = folder.appendingPathComponent("second.tex")
        try "\\label{k}".write(to: first, atomically: true, encoding: .utf8)
        try "\\label{other}".write(to: second, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        let server = LaTeXLanguageServer()
        _ = try await call(server, "initialize", ["initializationOptions": ["fileChangeNotifications": true]], id: 1)
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": root.absoluteString, "languageId": "latex", "version": 1, "text": "\\input{alias}\\ref{k}"]])
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
        let changed = try await call(server, "workspace/didChangeWatchedFiles", ["changes": [["uri": link.absoluteString, "type": 2]]])
        #expect(Set(await server.lastProjectUpdates.keys) == [root])
        #expect(await server.lastProjectUpdates[root]?.removedDocuments == [first])
        let issues = try #require(published(changed, for: root)?["diagnostics"] as? [[String: Any]])
        #expect(issues.first?["message"] as? String == "Unresolved reference ‘k’")
    }
    @Test func failedOrCancelledRefreshRetainsPendingDiskInvalidations() async throws {
        for cancel in [false, true] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let root = folder.appendingPathComponent("main.tex"), a = folder.appendingPathComponent("a.tex"), b = folder.appendingPathComponent("b.tex")
            try "\\label{k}".write(to: a, atomically: true, encoding: .utf8)
            try "plain".write(to: b, atomically: true, encoding: .utf8)
            let server = LaTeXLanguageServer()
            _ = try await call(server, "initialize", ["initializationOptions": ["fileChangeNotifications": true]], id: 1)
            _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": root.absoluteString, "languageId": "latex", "version": 1, "text": "\\input{a}\\input{b}\\ref{k}"]])
            try "\\label{new}".write(to: a, atomically: true, encoding: .utf8)
            if cancel {
                let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 2, "method": "textDocument/definition", "params": ["textDocument": uri(root), "position": ["line": 0, "character": 22]]])
                let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return await server.process(body) }
                _ = await task.value
            } else {
                try String(repeating: "x", count: 8 * 1024 * 1024 + 1).write(to: b, atomically: true, encoding: .utf8)
                let failed = try await call(server, "workspace/didChangeWatchedFiles", ["changes": [["uri": a.absoluteString, "type": 2], ["uri": b.absoluteString, "type": 2]]])
                #expect((published(failed, for: root)?["diagnostics"] as? [[String: Any]])?.contains { ($0["message"] as? String)?.contains("Cannot analyze") == true } == true)
            }
            // The previously reported change to a must not be lost when the
            // next notification contains only b. Retry requires a full rescan.
            try "fixed".write(to: b, atomically: true, encoding: .utf8)
            let retried = try await call(server, "workspace/didChangeWatchedFiles", ["changes": [["uri": b.absoluteString, "type": 2]]])
            #expect(await server.lastProjectUpdates[root]?.loadedFiles == [a, b])
            let issues = try #require(published(retried, for: root)?["diagnostics"] as? [[String: Any]])
            #expect(issues.first?["message"] as? String == "Unresolved reference ‘k’")
        }
    }
    @Test func missingDependencyCreationAndRemovalClearOldBindingsAndDiagnostics() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex"), child = folder.appendingPathComponent("child.tex")
        let server = LaTeXLanguageServer()
        _ = try await call(server, "initialize", ["initializationOptions": ["fileChangeNotifications": true]], id: 1)
        let opened = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": root.absoluteString, "languageId": "latex", "version": 1, "text": "\\input{child}\\ref{k}"]])
        #expect((published(opened, for: root)?["diagnostics"] as? [Any])?.isEmpty == false)
        try "\\label{k}".write(to: child, atomically: true, encoding: .utf8)
        let created = try await call(server, "workspace/didChangeWatchedFiles", ["changes": [["uri": child.absoluteString, "type": 1]]])
        #expect((published(created, for: root)?["diagnostics"] as? [Any])?.isEmpty == true)
        #expect(await server.lastProjectUpdates[root]?.reindexedDocuments == [child])
        try FileManager.default.removeItem(at: child)
        let removed = try await call(server, "workspace/didChangeWatchedFiles", ["changes": [["uri": child.absoluteString, "type": 3]]])
        #expect((published(removed, for: child)?["diagnostics"] as? [Any])?.isEmpty == true)
        #expect((published(removed, for: root)?["diagnostics"] as? [Any])?.isEmpty == false)
        #expect(await server.lastProjectUpdates[root]?.removedDocuments == [child])
    }
}
