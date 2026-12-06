import Foundation
import CoreFoundation
import LaTeXLanguage
import BibTeXLanguage
import LanguageTooling
import IncrementalParsing

/// The stdio driver dispatches complete messages serially. Keeping analysis
/// and protocol writes in that order prevents stale diagnostics overtaking edits.
/// This adapter owns client buffers and wire values; language policy stays in
/// LaTeXProjectSession, LaTeXParser and BibTeXParser.
public actor LaTeXLanguageServer {
    private enum State { case new, running, shutdown }
    private var state = State.new
    public private(set) var terminationStatus: Int32?
    private struct Document {
        let uri: String
        let language: String
        var version: Int
        var text: String
    }
    private struct SyntaxCache {
        var source: String
        var parser: LaTeXParser
        var diagnostics: [LanguageProviderDiagnostic]
    }
    private var documents: [URL: Document] = [:]
    private var sessions: [URL: LaTeXProjectSession] = [:]
    private var syntax: [URL: SyntaxCache] = [:]
    private var contexts: [(URL, LaTeXProjectSession.Analysis)] = []
    private var published: [URL: String] = [:]
    private var clientURIs: [URL: String] = [:]
    private var rootDocument: URL?
    public init() {}

    /// JSON stays actor-local; only byte buffers cross the transport boundary.
    public func process(_ body: Data) async -> [Data] {
        let value: Any
        do {
            guard String(data: body, encoding: .utf8) != nil else { throw Invalid.params }
            value = try JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])
        }
        catch { return encode([failure(NSNull(), -32700, "Parse error")]) }
        guard let message = value as? [String: Any], message["jsonrpc"] as? String == "2.0",
              let method = message["method"] as? String,
              message["id"].map(validID) ?? true else {
            return encode([failure(NSNull(), -32600, "Invalid request")])
        }
        let id = message["id"]
        if method == "exit" {
            terminationStatus = state == .shutdown ? 0 : 1
            return []
        }
        if method == "initialize" {
            guard let id else { return [] }
            guard state == .new else { return encode([failure(id, -32600, "Already initialized")]) }
            do {
                let params = try object(message["params"])
                if let options = params["initializationOptions"] as? [String: Any], let root = options["rootDocument"] {
                    rootDocument = try fileURL(root)
                }
                state = .running
                return encode([success(id, ["capabilities": [
                    "positionEncoding": "utf-16",
                    "textDocumentSync": ["openClose": true, "change": 2, "save": ["includeText": false]],
                    "definitionProvider": true,
                ], "serverInfo": ["name": "latex-language-server"]])])
            } catch { return encode([failure(id, -32602, "Invalid initialize parameters")]) }
        }
        guard state == .running else {
            return id.map { encode([failure($0, state == .new ? -32002 : -32600,
                                            state == .new ? "Server not initialized" : "Server has shut down")]) } ?? []
        }
        if method == "shutdown" {
            guard let id else { return [] }
            state = .shutdown
            return encode([success(id, NSNull())])
        }
        if let id, ["initialized", "textDocument/didOpen", "textDocument/didChange", "textDocument/didClose",
                    "textDocument/didSave", "workspace/didChangeWatchedFiles", "$/cancelRequest"].contains(method) {
            return encode([failure(id, -32600, "This method is a notification")])
        }
        do {
            let params = try object(message["params"] ?? [:])
            switch method {
            case "initialized", "$/cancelRequest": return []
            case "textDocument/didOpen":
                let item = try object(params["textDocument"])
                let url = try fileURL(item["uri"])
                guard documents[url] == nil, let uri = item["uri"] as? String,
                      let language = item["languageId"] as? String,
                      ["latex", "tex", "plaintex", "bibtex", "bib"].contains(language),
                      let text = item["text"] as? String, let version = integer(item["version"]) else { throw Invalid.params }
                clientURIs[url] = uri
                documents[url] = .init(uri: uri, language: language, version: version, text: text)
                return encode(await refresh())
            case "textDocument/didChange":
                let item = try object(params["textDocument"])
                let url = try fileURL(item["uri"])
                guard var document = documents[url], let version = integer(item["version"]),
                      version > document.version, let changes = params["contentChanges"] as? [[String: Any]],
                      !changes.isEmpty else { throw Invalid.params }
                // Apply each range to the result of the preceding change, and
                // commit atomically only when every UTF-16 boundary is valid.
                var text = document.text
                for change in changes {
                    guard let replacement = change["text"] as? String else { throw Invalid.params }
                    if let range = change["range"] {
                        let offsets = try sourceRange(range, text: text)
                        guard let swiftRange = Range(NSRange(location: offsets.location, length: offsets.length), in: text) else {
                            throw Invalid.params
                        }
                        text.replaceSubrange(swiftRange, with: replacement)
                    } else { text = replacement }
                }
                document.text = text
                document.version = version
                documents[url] = document
                return encode(await refresh())
            case "textDocument/didClose":
                let url = try fileURL(object(params["textDocument"])["uri"])
                documents.removeValue(forKey: url)
                return encode(await refresh())
            case "textDocument/didSave", "workspace/didChangeWatchedFiles":
                return encode(await refresh())
            case "textDocument/definition":
                guard let id else { return [] }
                let url = try fileURL(object(params["textDocument"])["uri"])
                guard let document = documents[url] else { throw Invalid.params }
                let offset = try position(params["position"], text: document.text)
                var output = await refresh()
                let target = contexts.first { $0.1.sources[url] != nil }?.1.definition(in: url, at: offset)
                let result: Any
                if let target {
                    let range = SourceRange(target.range.lowerBound, target.range.upperBound)
                    result = ["uri": uri(target.url), "range": wireRange(range, source: target.source)]
                } else { result = NSNull() }
                output.append(success(id, result))
                return encode(output)
            default:
                return id.map { encode([failure($0, -32601, "Method not found: \(method)")]) } ?? []
            }
        } catch {
            if let id { return encode([failure(id, -32602, "Invalid parameters for \(method)")]) }
            // Invalid notifications must not receive JSON-RPC responses. Log
            // them so a client can diagnose a rejected edit and resend full text.
            return encode([["jsonrpc": "2.0", "method": "window/logMessage", "params": [
                "type": 2, "message": "Rejected \(method): invalid parameters or stale document version",
            ]]])
        }
    }

    private func refresh() async -> [[String: Any]] {
        let overlays = documents.mapValues(\.text)
        var roots = documents.filter { isTeX($0.key) }.map(\.key)
        if let rootDocument, !roots.contains(rootDocument) { roots.append(rootDocument) }
        var candidates: [(URL, LaTeXProjectSession.Analysis)] = []
        var issues: [URL: [LanguageProviderDiagnostic]] = [:]
        var sources = overlays
        for root in roots.sorted(by: { $0.path < $1.path }) {
            let session = sessions[root] ?? LaTeXProjectSession()
            sessions[root] = session
            do {
                guard let source = try overlays[root] ?? Self.load(root) else {
                    sources[root] = ""
                    issues[root] = [.init(severity: .warning, message: "Cannot read configured root document",
                                          range: .init(location: 0, length: 0))]
                    continue
                }
                sources[root] = source
                let result = try await session.analyze(root: root, source: source, overlays: overlays, load: Self.load)
                candidates.append((root, result))
            } catch {
                issues[root, default: []].append(.init(severity: .error, message: "Cannot analyze LaTeX project: \(error)",
                                                      range: .init(location: 0, length: 0)))
            }
        }
        // A chapter opened alongside its root uses the root's bindings. An
        // explicit root wins; otherwise prefer the largest containing closure.
        candidates.sort {
            if ($0.0 == rootDocument) != ($1.0 == rootDocument) { return $0.0 == rootDocument }
            if $0.1.sources.count != $1.1.sources.count { return $0.1.sources.count > $1.1.sources.count }
            return $0.0.path < $1.0.path
        }
        contexts = []
        var covered = Set<URL>()
        for candidate in candidates where !covered.contains(candidate.0) {
            contexts.append(candidate)
            for (url, text) in candidate.1.sources where covered.insert(url).inserted {
                sources[url] = text
                issues[url] = candidate.1.diagnostics[url] ?? []
            }
        }
        for (url, text) in sources {
            do {
                if isTeX(url) {
                    issues[url, default: []] += try syntaxDiagnostics(url: url, text: text)
                } else if !covered.contains(url) {
                    issues[url, default: []] += try BibTeXParser().parse(text).diagnostics
                }
            } catch {
                issues[url, default: []].append(.init(severity: .error, message: "Cannot analyze source: \(error)",
                                                      range: .init(location: 0, length: 0)))
            }
        }
        let current = Set(sources.keys)
        var output: [[String: Any]] = []
        for url in current.union(published.keys).sorted(by: { $0.path < $1.path }) {
            if let previous = published[url], previous != uri(url) {
                output.append(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics",
                               "params": ["uri": previous, "diagnostics": []]])
            }
            let text = sources[url] ?? ""
            let diagnostics = (issues[url] ?? []).map { item -> [String: Any] in
                ["range": wireRange(item.range, source: text), "message": item.message,
                 "severity": item.severity == .error ? 1 : item.severity == .warning ? 2 : 3,
                 "source": "latex-language-server"]
            }
            var params: [String: Any] = ["uri": uri(url), "diagnostics": diagnostics]
            if let document = documents[url] { params["version"] = document.version }
            output.append(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": params])
        }
        published = Dictionary(uniqueKeysWithValues: current.map { ($0, uri($0)) })
        clientURIs = clientURIs.filter { current.contains($0.key) }
        syntax = syntax.filter { current.contains($0.key) }
        sessions = sessions.filter { roots.contains($0.key) }
        return output
    }

    private func syntaxDiagnostics(url: URL, text: String) throws -> [LanguageProviderDiagnostic] {
        if let cached = syntax[url], cached.source == text { return cached.diagnostics }
        var parser = try syntax[url]?.parser ?? LaTeXParser()
        let old = syntax[url]?.source
        // Coalesce even multi-change notifications into one exact edit. The
        // parser retains its safe checkpoints; use Character boundaries so the
        // difference never bisects a surrogate pair or grapheme cluster.
        var prefix = 0
        var suffix = 0
        if let old {
            let before = Array(old), after = Array(text)
            while prefix < min(before.count, after.count), before[prefix] == after[prefix] { prefix += 1 }
            while suffix < min(before.count, after.count) - prefix,
                  before[before.count - suffix - 1] == after[after.count - suffix - 1] { suffix += 1 }
            let start = String(before.prefix(prefix)).utf16.count
            let end = old.utf16.count - String(before.suffix(suffix)).utf16.count
            let replacementLength = text.utf16.count - start - String(after.suffix(suffix)).utf16.count
            let parsed = parser.parse(text, edit: start..<end, replacementLength: replacementLength)
            let diagnostics = repairDiagnostics(parsed)
            syntax[url] = .init(source: text, parser: parser, diagnostics: diagnostics)
            return diagnostics
        }
        let diagnostics = repairDiagnostics(parser.parse(text))
        syntax[url] = .init(source: text, parser: parser, diagnostics: diagnostics)
        return diagnostics
    }

    private func repairDiagnostics(_ syntax: LaTeXSyntax) -> [LanguageProviderDiagnostic] {
        syntax.recovery.events.compactMap { event in
            guard case .insert(let delimiter, let offset) = event.action else { return nil }
            return .init(id: event.id, severity: .warning, message: "Missing \(delimiter.rawValue)",
                         range: .init(location: offset, length: 0))
        }
    }
    private func isTeX(_ url: URL) -> Bool {
        if let document = documents[url] { return ["latex", "tex", "plaintex"].contains(document.language) }
        return url.pathExtension.lowercased() != "bib"
    }
    private func uri(_ url: URL) -> String { clientURIs[url] ?? url.absoluteString }
    private static func load(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try String(contentsOf: url, encoding: .utf8)
    }
    private enum Invalid: Error { case params }
    private func object(_ value: Any?) throws -> [String: Any] {
        guard let result = value as? [String: Any] else { throw Invalid.params }
        return result
    }
    private func integer(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue.rounded() == value.doubleValue,
              value.doubleValue >= Double(Int.min), value.doubleValue < Double(Int.max) else { return nil }
        return value.intValue
    }
    private func validID(_ value: Any) -> Bool { value is String || value is NSNull || integer(value) != nil }
    private func fileURL(_ value: Any?) throws -> URL {
        guard let value = value as? String, let url = URL(string: value), url.isFileURL,
              url.host == nil || url.host == "" || url.host == "localhost", url.path.hasPrefix("/") else { throw Invalid.params }
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }
    private func position(_ value: Any?, text: String) throws -> Int {
        let item = try object(value)
        guard let line = integer(item["line"]), let character = integer(item["character"]),
              line >= 0, character >= 0,
              let offset = SourceLineMap(text).offset(of: .init(line: line, character: character)) else { throw Invalid.params }
        return offset
    }
    private func sourceRange(_ value: Any, text: String) throws -> SourceRange {
        let item = try object(value)
        let start = try position(item["start"], text: text)
        let end = try position(item["end"], text: text)
        guard end >= start else { throw Invalid.params }
        let units = Array(text.utf16)
        for offset in [start, end] where offset > 0 && offset < units.count {
            if (0xD800...0xDBFF).contains(units[offset - 1]), (0xDC00...0xDFFF).contains(units[offset]) {
                throw Invalid.params
            }
        }
        return .init(start, end)
    }
    private func wireRange(_ range: SourceRange, source: String) -> [String: Any] {
        let mapped = SourceLineMap(source).toolingRange(range)
        return ["start": ["line": mapped.start.line, "character": mapped.start.character],
                "end": ["line": mapped.end.line, "character": mapped.end.character]]
    }
    private func success(_ id: Any, _ result: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
    private func failure(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }
    private func encode(_ messages: [[String: Any]]) -> [Data] {
        messages.compactMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
    }
}
