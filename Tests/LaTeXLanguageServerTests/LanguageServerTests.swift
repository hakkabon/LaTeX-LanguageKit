import Foundation
import Testing
@testable import LaTeXLanguageServer

@MainActor
struct LanguageServerTests {
    private func send(_ server: LaTeXLanguageServer, _ method: String, id: Any? = nil,
                      params: [String: Any] = [:]) async throws -> [[String: Any]] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        let data = try JSONSerialization.data(withJSONObject: message)
        let output = await server.process(data)
        return try output.map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
    }
    private func initialize(_ server: LaTeXLanguageServer, root: URL? = nil) async throws {
        let output = try await send(server, "initialize", id: "init", params:
            root.map { ["initializationOptions": ["rootDocument": $0.absoluteString]] } ?? [:])
        let result = try #require(output.first?["result"] as? [String: Any])
        let capabilities = try #require(result["capabilities"] as? [String: Any])
        #expect(capabilities["positionEncoding"] as? String == "utf-16")
        #expect(capabilities["definitionProvider"] as? Bool == true)
        #expect(capabilities["completionProvider"] == nil)
    }
    private func open(_ server: LaTeXLanguageServer, url: URL, text: String, language: String = "latex") async throws -> [[String: Any]] {
        try await send(server, "textDocument/didOpen", params: ["textDocument": [
            "uri": url.absoluteString, "languageId": language, "version": 1, "text": text]])
    }
    private func diagnostics(_ messages: [[String: Any]], uri: String) -> [[String: Any]] {
        messages.compactMap { $0["params"] as? [String: Any] }.last { $0["uri"] as? String == uri }?["diagnostics"] as? [[String: Any]] ?? []
    }
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func lifecycleAndProtocolErrors() async throws {
        let server = LaTeXLanguageServer()
        let early = try await send(server, "textDocument/definition", id: 1)
        #expect((early.first?["error"] as? [String: Any])?["code"] as? Int == -32002)
        try await initialize(server)
        let unknown = try await send(server, "not/a/method", id: "unknown")
        #expect(unknown.first?["id"] as? String == "unknown")
        #expect((unknown.first?["error"] as? [String: Any])?["code"] as? Int == -32601)
        let malformed = await server.process(Data("{invalid".utf8))
        let error = try #require(JSONSerialization.jsonObject(with: malformed[0]) as? [String: Any])
        #expect((error["error"] as? [String: Any])?["code"] as? Int == -32700)
        let stopped = try await send(server, "shutdown", id: 9)
        #expect(stopped.first?["result"] is NSNull)
        let after = try await send(server, "textDocument/definition", id: 10)
        #expect((after.first?["error"] as? [String: Any])?["code"] as? Int == -32600)
        _ = try await send(server, "exit")
        #expect(await server.terminationStatus == 0)
        let abrupt = LaTeXLanguageServer()
        _ = try await send(abrupt, "exit")
        #expect(await abrupt.terminationStatus == 1)
    }

    @Test func citationsUseUnsavedBuffersAndClosingRestoresDisk() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex")
        let bib = folder.appendingPathComponent("refs.bib")
        try "@book{old,title={Disk}}".write(to: bib, atomically: true, encoding: .utf8)
        let source = "😀\\bibliography{refs} \\cite{new}"
        let server = LaTeXLanguageServer()
        try await initialize(server)
        let initial = try await open(server, url: root, text: source)
        #expect(diagnostics(initial, uri: root.absoluteString).contains { ($0["message"] as? String) == "Unresolved citation ‘new’" })
        let updated = try await open(server, url: bib, text: "😀\n@book{new,title={Buffer}}", language: "bibtex")
        #expect(diagnostics(updated, uri: root.absoluteString).isEmpty)
        let definition = try await send(server, "textDocument/definition", id: 3, params: [
            "textDocument": ["uri": root.absoluteString],
            "position": ["line": 0, "character": (source as NSString).range(of: "new").location]])
        let target = try #require(definition.last?["result"] as? [String: Any])
        #expect(target["uri"] as? String == bib.absoluteString)
        let range = try #require(target["range"] as? [String: Any])
        #expect((range["start"] as? [String: Any])?["line"] as? Int == 1)
        #expect((range["start"] as? [String: Any])?["character"] as? Int == 6)
        let closed = try await send(server, "textDocument/didClose", params: ["textDocument": ["uri": bib.absoluteString]])
        #expect(diagnostics(closed, uri: root.absoluteString).count == 1)
        let rootClosed = try await send(server, "textDocument/didClose", params: ["textDocument": ["uri": root.absoluteString]])
        let cleared = rootClosed.compactMap { $0["params"] as? [String: Any] }
        #expect(cleared.contains { $0["uri"] as? String == root.absoluteString && ($0["diagnostics"] as? [Any])?.isEmpty == true })
        #expect(cleared.contains { $0["uri"] as? String == bib.absoluteString && ($0["diagnostics"] as? [Any])?.isEmpty == true })
    }

    @Test func containingRootResolvesReferencesInsideAnOpenedChapter() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex")
        let chapter = folder.appendingPathComponent("chapter.tex")
        let source = "\\label{intro} \\input{chapter}"
        try "\\ref{intro}".write(to: chapter, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        try await initialize(server)
        _ = try await open(server, url: root, text: source)
        let child = try await open(server, url: chapter, text: "\\ref{intro}")
        #expect(diagnostics(child, uri: chapter.absoluteString).isEmpty)
        let definition = try await send(server, "textDocument/definition", id: 4, params: [
            "textDocument": ["uri": chapter.absoluteString], "position": ["line": 0, "character": 6]])
        #expect((definition.last?["result"] as? [String: Any])?["uri"] as? String == root.absoluteString)
    }

    @Test func editsUseSequentialUTF16RangesAndRejectStaleOrSplitSurrogateChanges() async throws {
        let server = LaTeXLanguageServer()
        try await initialize(server)
        let url = URL(fileURLWithPath: "/tmp/lsp-edits.tex")
        _ = try await open(server, url: url, text: "😀\r\n\\textbf{open")
        let messages = try await send(server, "textDocument/didChange", params: [
            "textDocument": ["uri": url.absoluteString, "version": 2], "contentChanges": [
                ["range": ["start": ["line": 1, "character": 12], "end": ["line": 1, "character": 12]], "text": "}"],
                ["range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 2]], "text": "日本語"]]])
        #expect(diagnostics(messages, uri: url.absoluteString).isEmpty)
        let stale = try await send(server, "textDocument/didChange", params: [
            "textDocument": ["uri": url.absoluteString, "version": 2], "contentChanges": [["text": "\\ref{wrong}"]]])
        #expect(stale.first?["method"] as? String == "window/logMessage")
        let reset = try await send(server, "textDocument/didChange", params: [
            "textDocument": ["uri": url.absoluteString, "version": 3], "contentChanges": [["text": "😀"]]])
        #expect(diagnostics(reset, uri: url.absoluteString).isEmpty)
        let split = try await send(server, "textDocument/didChange", params: [
            "textDocument": ["uri": url.absoluteString, "version": 4], "contentChanges": [
                ["range": ["start": ["line": 0, "character": 1], "end": ["line": 0, "character": 2]], "text": "x"]]])
        #expect(split.first?["method"] as? String == "window/logMessage")
        let negative = try await send(server, "textDocument/definition", id: 5, params: [
            "textDocument": ["uri": url.absoluteString], "position": ["line": -1, "character": 0]])
        #expect((negative.last?["error"] as? [String: Any])?["code"] as? Int == -32602)
    }

    @Test func incrementalDiagnosticsMatchAFreshServerAcrossInterruptedEdits() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex")
        let bib = folder.appendingPathComponent("refs.bib")
        try "@book{k,title={Known}}".write(to: bib, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        try await initialize(server)
        _ = try await open(server, url: root, text: "")
        let samples = [
            "\\bibliography{refs}\\cite{k}",
            "😀\r\n\\textbf{unfinished", "😀\r\n\\textbf{finished}",
            "\\begin{document}\\label{key}\\ref{key}\\end{document}",
            "\\begin{document}\\label{key}\\ref{changed}",
            "\\bibliography{refs}\\cite{missing, k}", "\\bibliography{refs}\\cite{k}",
            "日本語\n\\begin{verbatim}\\ref{ignored}\\end{verbatim}", "", "\\textbf{a {b} c}"]
        func normalized(_ messages: [[String: Any]]) throws -> [String: Data] {
            var result: [String: Data] = [:]
            for message in messages where message["method"] as? String == "textDocument/publishDiagnostics" {
                let params = try #require(message["params"] as? [String: Any])
                let uri = try #require(params["uri"] as? String)
                let diagnostics = try #require(params["diagnostics"] as? [Any])
                // A clearing notification is equivalent to no active diagnostics.
                if !diagnostics.isEmpty { result[uri] = try JSONSerialization.data(withJSONObject: diagnostics, options: [.sortedKeys]) }
            }
            return result
        }
        for (index, text) in samples.enumerated() {
            let incremental = try await send(server, "textDocument/didChange", params: [
                "textDocument": ["uri": root.absoluteString, "version": index + 2],
                "contentChanges": [["text": text]]])
            let fresh = LaTeXLanguageServer()
            try await initialize(fresh)
            let complete = try await open(fresh, url: root, text: text)
            #expect(try normalized(incremental) == normalized(complete))
        }
    }

    @Test func invalidEditBatchDoesNotPartiallyMutateTheDocument() async throws {
        let server = LaTeXLanguageServer()
        try await initialize(server)
        let url = URL(fileURLWithPath: "/tmp/lsp-atomic.tex")
        _ = try await open(server, url: url, text: "\\label{k}\\ref{k}")
        let invalid = try await send(server, "textDocument/didChange", params: [
            "textDocument": ["uri": url.absoluteString, "version": 2], "contentChanges": [
                ["text": "broken"],
                ["range": ["start": ["line": 99, "character": 0], "end": ["line": 99, "character": 1]], "text": "x"]]])
        #expect(invalid.first?["method"] as? String == "window/logMessage")
        let probe = try await send(server, "textDocument/definition", id: "probe", params: [
            "textDocument": ["uri": url.absoluteString], "position": ["line": 0, "character": 14]])
        #expect((probe.last?["result"] as? [String: Any])?["uri"] as? String == url.absoluteString)
        let wrongKind = try await send(server, "textDocument/didClose", id: 88, params: ["textDocument": ["uri": url.absoluteString]])
        #expect((wrongKind.first?["error"] as? [String: Any])?["code"] as? Int == -32600)
    }

    @Test func explicitRootAndDiskWatcherRefreshUseTheSharedProject() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("main.tex")
        let bib = folder.appendingPathComponent("refs.bib")
        let chapter = folder.appendingPathComponent("child.tex")
        try "\\bibliography{refs}\\input{child}".write(to: root, atomically: true, encoding: .utf8)
        try "\\cite{k}".write(to: chapter, atomically: true, encoding: .utf8)
        try "@book{k,title={Fine}}".write(to: bib, atomically: true, encoding: .utf8)
        let server = LaTeXLanguageServer()
        try await initialize(server, root: root)
        let opened = try await open(server, url: chapter, text: "\\cite{k}")
        #expect(diagnostics(opened, uri: chapter.absoluteString).isEmpty)
        try "@book{renamed,title={Fine}}".write(to: bib, atomically: true, encoding: .utf8)
        let refreshed = try await send(server, "workspace/didChangeWatchedFiles", params: ["changes": [["uri": bib.absoluteString, "type": 2]]])
        #expect(diagnostics(refreshed, uri: chapter.absoluteString).count == 1)
    }
}

struct LSPFramingTests {
    @Test func fragmentedAndCoalescedFramesCountUTF8Bytes() throws {
        let body = Data(#"{"jsonrpc":"2.0","method":"example","params":{"text":"😀日本語"}}"#.utf8)
        let wire = LSPFrameDecoder.encode(body)
        var decoder = LSPFrameDecoder()
        for byte in wire.dropLast() {
            decoder.append(Data([byte]))
            #expect(try decoder.next() == nil)
        }
        decoder.append(Data(wire.suffix(1)) + wire)
        #expect(try decoder.next() == body)
        #expect(try decoder.next() == body)
        #expect(try decoder.next() == nil)
        try decoder.finish()
    }
    @Test func malformedLengthsAndTruncatedMessagesAreRejected() throws {
        for header in ["Content-Length: -1", "Content-Length: 9000000", "Content-Length: 1\r\nContent-Length: 1", "X-Other: 1"] {
            var decoder = LSPFrameDecoder()
            decoder.append(Data((header + "\r\n\r\n").utf8))
            #expect(throws: (any Error).self) { try decoder.next() }
        }
        var decoder = LSPFrameDecoder()
        decoder.append(Data("Content-Length: 20\r\n\r\n{}".utf8))
        #expect(try decoder.next() == nil)
        #expect(throws: (any Error).self) { try decoder.finish() }
    }
}
