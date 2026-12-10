import Foundation
import CoreFoundation
import LaTeXLanguage
import BibTeXLanguage
import LanguageTooling
import LanguageToolingLSP
import IncrementalParsing

/// The stdio driver dispatches complete messages serially. Keeping analysis
/// and protocol writes in that order prevents stale diagnostics overtaking edits.
/// This adapter owns client buffers and wire values; language policy stays in
/// LaTeXProjectSession, LaTeXParser and BibTeXParser.
public actor LaTeXLanguageServer {
    private enum State { case new, running, shutdown }
    private var quickFixesEnabled = false
    private var renameEnabled = false
    private var trustsFileChangeNotifications = false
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
        var recovery: LaTeXRecoveryTooling
        var editing: LaTeXEditingFeatures
    }
    private var documents: [URL: Document] = [:]
    private var sessions: [URL: LaTeXProjectSession] = [:]
    private var syntax: [URL: SyntaxCache] = [:]
    private var contexts: [(URL, LaTeXProjectSession.Analysis)] = []
    private var published: [URL: String] = [:]
    private var publishedPayloads: [URL: Data] = [:]
    private var rootsNeedingRescan: Set<URL> = []
    private var rootAnalyses: [URL: LaTeXProjectSession.Analysis] = [:]
    private var previousOverlays: [URL: String] = [:]
    /// Actual work from roots analyzed by the last refresh; skipped roots have
    /// no entry. This is host evidence, not an extra debugging wire endpoint.
    public private(set) var lastProjectUpdates: [URL: LaTeXProjectSession.UpdateMetrics] = [:]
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
                if let options = params["initializationOptions"] as? [String: Any], let raw = options["fileChangeNotifications"] {
                    guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw Invalid.params }
                    trustsFileChangeNotifications = flag.boolValue
                }
                let client = params["capabilities"] as? [String: Any] ?? [:]
                quickFixesEnabled = LSPCodeActions.supportsQuickFixes(client)
                renameEnabled = LSPCodeActions.supportsVersionedEdits(client)
                var capabilities: [String: Any] = ["positionEncoding": "utf-16",
                    "textDocumentSync": ["openClose": true, "change": 2, "save": ["includeText": false]],
                    "definitionProvider": true, "referencesProvider": true]
                if renameEnabled { capabilities["renameProvider"] = ["prepareProvider": true] }
                if quickFixesEnabled { capabilities["codeActionProvider"] = ["codeActionKinds": ["quickfix"]] }
                capabilities.merge(LSPLanguageFeatures(completion: true, hover: true, semanticTokens: true, completionTriggerCharacters: ["\\", "{", ","]).capabilities) { _, new in new }
                state = .running
                return encode([success(id, ["capabilities": capabilities,
                    "serverInfo": ["name": "latex-language-server"]])])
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
                return encode(await refresh(changedFiles: []))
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
                return encode(await refresh(changedFiles: []))
            case "textDocument/didClose":
                let url = try fileURL(object(params["textDocument"])["uri"])
                documents.removeValue(forKey: url)
                return encode(await refresh(changedFiles: []))
            case "textDocument/didSave":
                let url = try fileURL(object(params["textDocument"])["uri"])
                return encode(await refresh(changedFiles: [url]))
            case "workspace/didChangeWatchedFiles":
                guard let changes = params["changes"] as? [[String: Any]] else { throw Invalid.params }
                var changed: Set<URL> = []
                for change in changes {
                    guard let type = integer(change["type"]), (1...3).contains(type) else { throw Invalid.params }
                    changed.insert(try fileURL(change["uri"], resolveSymlinks: false))
                    changed.insert(try fileURL(change["uri"]))
                }
                return encode(await refresh(changedFiles: changed))
            case "textDocument/completion", "textDocument/hover", "textDocument/semanticTokens/full":
                guard let id else { return [] }
                let url = try fileURL(object(params["textDocument"])["uri"])
                guard let document = documents[url] else { throw Invalid.params }
                let analysis = contexts.first { $0.1.sources[url] != nil }?.1
                let result: Data
                if method == "textDocument/semanticTokens/full" {
                    let tokens = (syntax[url]?.editing.semanticTokens ?? []) + (analysis?.semanticTokens(in: url) ?? [])
                    let encoded = SemanticTokenEncoder.encode(tokens, source: document.text, resultID: "latex:\(document.version)")
                    result = try LSPLanguageFeatures.semanticTokens(encoded, source: document.text)
                } else {
                    let offset = try position(params["position"], text: document.text)
                    if method == "textDocument/completion" {
                        let items = syntax[url]?.editing.completions(at: offset,
                            labels: analysis?.completionKeys(citation: false) ?? [], citations: analysis?.completionKeys(citation: true) ?? []) ?? []
                        result = try LSPLanguageFeatures.completion(items, source: document.text)
                    } else {
                        result = try LSPLanguageFeatures.hover(analysis?.hover(in: url, at: offset) ?? syntax[url]?.editing.hover(at: offset), source: document.text)
                    }
                }
                try Task.checkCancellation()
                return encode([success(id, try JSONSerialization.jsonObject(with: result, options: [.fragmentsAllowed]))])
            case "textDocument/references", "textDocument/prepareRename", "textDocument/rename":
                guard let id else { return [] }
                if method != "textDocument/references", !renameEnabled {
                    return encode([failure(id, -32601, "Versioned rename is not supported")])
                }
                let url = try fileURL(object(params["textDocument"])["uri"])
                guard let document = documents[url] else { throw Invalid.params }
                let offset = try position(params["position"], text: document.text)
                var output = await refresh()
                let analyses = try bindingContexts(in: url, at: offset)
                if method == "textDocument/references" {
                    let context = try object(params["context"])
                    guard let flag = context["includeDeclaration"] as? NSNumber,
                          CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw Invalid.params }
                    var seen = Set<String>()
                    let targets = analyses.flatMap { $0.references(in: url, at: offset, includeDeclaration: flag.boolValue) }
                    let locations: [[String: Any]] = targets.compactMap { target in
                        guard seen.insert("\(target.url.absoluteString):\(target.range)").inserted else { return nil }
                        return ["uri": uri(target.url), "range": wireRange(.init(target.range.lowerBound, target.range.upperBound), source: target.source)]
                    }
                    output.append(success(id, locations))
                } else if method == "textDocument/prepareRename" {
                    let target = analyses.first?.prepareRename(in: url, at: offset)
                    let result: Any
                    if let target {
                        result = ["range": ["start": ["line": target.range.start.line, "character": target.range.start.character],
                            "end": ["line": target.range.end.line, "character": target.range.end.character]], "placeholder": target.placeholder]
                    } else { result = NSNull() }
                    output.append(success(id, result))
                } else {
                    guard let name = params["newName"] as? String else { throw Invalid.params }
                    guard !analyses.isEmpty else { throw ToolingRenameError("No unambiguous key at this position") }
                    if let rootDocument, !contexts.contains(where: { $0.0 == rootDocument }) {
                        throw ToolingRenameError("Cannot rename without the configured root document")
                    }
                    var plans: [ToolingDocumentURI: Set<ToolingTextEdit>] = [:]
                    for analysis in analyses {
                        let plan = try analysis.rename(in: url, at: offset, to: name)
                        for (uri, edits) in plan.changes { plans[uri, default: []].formUnion(edits) }
                    }
                    var changes: [[String: Any]] = []
                    for key in plans.keys.sorted() {
                        let targetURL = try fileURL(key.rawValue)
                        guard let source = analyses.compactMap({ $0.sources[targetURL] }).first else { throw Invalid.params }
                        let edits = plans[key]!.sorted { $0.range.location < $1.range.location }.map {
                            ["range": wireRange($0.range, source: source), "newText": $0.replacement] as [String: Any]
                        }
                        // Closed files use LSP's null version; open buffers always
                        // use their current client version. The server writes no files.
                        let version: Any = documents[targetURL].map { $0.version as Any } ?? NSNull()
                        changes.append(["textDocument": ["uri": uri(targetURL), "version": version], "edits": edits])
                    }
                    output.append(success(id, ["documentChanges": changes]))
                }
                return encode(output)
            case "textDocument/codeAction":
                guard let id else { return [] }
                let url = try fileURL(object(params["textDocument"])["uri"])
                guard let document = documents[url] else { throw Invalid.params }
                guard let rawRange = params["range"] else { throw Invalid.params }
                let requested = try sourceRange(rawRange, text: document.text)
                let context = try object(params["context"])
                guard context["diagnostics"] is [[String: Any]] else { throw Invalid.params }
                if let raw = context["only"] {
                    guard let only = raw as? [String] else { throw Invalid.params }
                    if !only.contains(where: { $0.isEmpty || $0 == "quickfix" }) {
                        return encode([success(id, [])])
                    }
                }
                guard quickFixesEnabled else { return encode([success(id, [])]) }
                _ = try syntaxDiagnostics(url: url, text: document.text)
                guard let recovery = syntax[url]?.recovery else { throw Invalid.params }
                return encode([success(id, LSPCodeActions.quickFixes(uri: document.uri, version: document.version,
                    source: document.text, diagnostics: recovery.diagnostics, repairs: recovery.recoveryEdits,
                    requested: requested, diagnosticSource: "latex-language-server",
                    replacement: LaTeXRecoveryTooling.recoveryReplacement))])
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
        } catch is CancellationError {
            return id.map { encode([failure($0, -32800, "Request cancelled")]) } ?? []
        } catch let error as ToolingRenameError {
            return id.map { encode([failure($0, -32803, error.reason)]) } ?? []
        } catch {
            if let id { return encode([failure(id, -32602, "Invalid parameters for \(method)")]) }
            // Invalid notifications must not receive JSON-RPC responses. Log
            // them so a client can diagnose a rejected edit and resend full text.
            return encode([["jsonrpc": "2.0", "method": "window/logMessage", "params": [
                "type": 2, "message": "Rejected \(method): invalid parameters or stale document version",
            ]]])
        }
    }

    /// A shared bibliography/chapter can belong to several open roots. Merge
    /// references only when all those contexts agree on the declaration; reject
    /// a conflicting interpretation instead of silently renaming one project.
    private func bindingContexts(in url: URL, at offset: Int) throws -> [LaTeXProjectSession.Analysis] {
        let analyses = contexts.map(\.1).filter { $0.sources[url] != nil }
        guard let first = analyses.first, first.prepareRename(in: url, at: offset) != nil,
              let declaration = first.definition(in: url, at: offset) else { return [] }
        for analysis in analyses {
            guard analysis.prepareRename(in: url, at: offset) != nil,
                  analysis.definition(in: url, at: offset) == declaration else {
                throw ToolingRenameError("Open projects disagree about this key's declaration")
            }
        }
        return analyses
    }

    private func refresh(changedFiles proposedChanges: Set<URL>? = nil) async -> [[String: Any]] {
        // Client capabilities alone do not promise a complete file watcher.
        // Without explicit host opt-in, editing retains conservative disk reads.
        let changedFiles = trustsFileChangeNotifications ? proposedChanges : nil
        let overlays = documents.mapValues(\.text)
        let overlayChanges = Set(overlays.keys).union(previousOverlays.keys).filter {
            guard let a = overlays[$0], let b = previousOverlays[$0] else { return true }
            return !a.utf8.elementsEqual(b.utf8)
        }
        let touched = Set(overlayChanges).union(changedFiles ?? [])
        var attemptedRoots: Set<URL> = []
        var nextAnalyses: [URL: LaTeXProjectSession.Analysis] = [:]
        var work: [URL: LaTeXProjectSession.UpdateMetrics] = [:]
        var roots = documents.filter { isTeX($0.key) }.map(\.key)
        if let rootDocument, !roots.contains(rootDocument) { roots.append(rootDocument) }
        var candidates: [(URL, LaTeXProjectSession.Analysis)] = []
        var issues: [URL: [LanguageProviderDiagnostic]] = [:]
        var sources = overlays
        for root in roots.sorted(by: { $0.path < $1.path }) {
            if changedFiles != nil, !rootsNeedingRescan.contains(root), let cached = rootAnalyses[root], cached.trackedFiles.isDisjoint(with: touched) {
                candidates.append((root, cached))
                nextAnalyses[root] = cached
                continue
            }
            attemptedRoots.insert(root)
            let session = sessions[root] ?? LaTeXProjectSession()
            sessions[root] = session
            do {
                let reusableRoot = changedFiles != nil && !rootsNeedingRescan.contains(root) && !touched.contains(root) ? rootAnalyses[root]?.sources[root] : nil
                guard let source = try overlays[root] ?? reusableRoot ?? Self.load(root) else {
                    sources[root] = ""
                    issues[root] = [.init(severity: .warning, message: "Cannot read configured root document",
                                          range: .init(location: 0, length: 0))]
                    continue
                }
                sources[root] = source
                let result = try await session.analyze(root: root, source: source, overlays: overlays, changedFiles: rootAnalyses[root] == nil || rootsNeedingRescan.contains(root) ? nil : changedFiles, load: Self.load)
                candidates.append((root, result))
                nextAnalyses[root] = result
                work[root] = result.updateMetrics
            } catch {
                // A failed batch was observed but not committed by the kit.
                // Its dirtiness must survive the next, different file event.
                rootsNeedingRescan.insert(root)
                issues[root, default: []].append(.init(severity: .error, message: "Cannot analyze LaTeX project: \(error)",
                                                      range: .init(location: 0, length: 0)))
            }
        }
        guard !Task.isCancelled else {
            rootsNeedingRescan.formUnion(attemptedRoots)
            return []
        }
        rootsNeedingRescan.subtract(nextAnalyses.keys)
        rootsNeedingRescan.formIntersection(roots)
        rootAnalyses = nextAnalyses
        previousOverlays = overlays
        lastProjectUpdates = work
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
        var payloads: [URL: Data] = [:]
        for url in current.union(published.keys).sorted(by: { $0.path < $1.path }) {
            if let previous = published[url], previous != uri(url) {
                output.append(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics",
                               "params": ["uri": previous, "diagnostics": []]])
            }
            let text = sources[url] ?? ""
            let diagnostics = (issues[url] ?? []).map { item -> [String: Any] in
                LSPCodeActions.diagnostic(item, source: text, name: "latex-language-server")
            }
            var params: [String: Any] = ["uri": uri(url), "diagnostics": diagnostics]
            if let document = documents[url] { params["version"] = document.version }
            // Version changes still publish, even if the messages are equal.
            // Unchanged closed-file diagnostics need no repeated notification.
            let payload = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])
            if !current.contains(url) || publishedPayloads[url] != payload {
                output.append(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": params])
            }
            if current.contains(url) { payloads[url] = payload }
        }
        publishedPayloads = payloads
        published = Dictionary(uniqueKeysWithValues: current.map { ($0, uri($0)) })
        clientURIs = clientURIs.filter { current.contains($0.key) }
        syntax = syntax.filter { current.contains($0.key) }
        sessions = sessions.filter { roots.contains($0.key) }
        return output
    }

    private func syntaxDiagnostics(url: URL, text: String) throws -> [LanguageProviderDiagnostic] {
        if let cached = syntax[url], cached.source.utf8.elementsEqual(text.utf8) { return cached.recovery.diagnostics }
        var parser = try syntax[url]?.parser ?? LaTeXParser()
        let old = syntax[url]?.source
        // Coalesce even multi-change notifications into one exact edit. The
        // parser retains its safe checkpoints; use Character boundaries so the
        // difference never bisects a surrogate pair or grapheme cluster.
        var prefix = 0
        var suffix = 0
        if let old {
            let before = Array(old), after = Array(text)
            // Character equality normalizes Unicode. Exact bytes are necessary:
            // composed/decomposed spellings can have different UTF-16 widths.
            func sameSpelling(_ lhs: Character, _ rhs: Character) -> Bool {
                String(lhs).utf8.elementsEqual(String(rhs).utf8)
            }
            while prefix < min(before.count, after.count), sameSpelling(before[prefix], after[prefix]) { prefix += 1 }
            while suffix < min(before.count, after.count) - prefix,
                  sameSpelling(before[before.count - suffix - 1], after[after.count - suffix - 1]) { suffix += 1 }
            let start = String(before.prefix(prefix)).utf16.count
            let end = old.utf16.count - String(before.suffix(suffix)).utf16.count
            let replacementLength = text.utf16.count - start - String(after.suffix(suffix)).utf16.count
            let parsed = parser.parse(text, edit: start..<end, replacementLength: replacementLength)
            let recovery = LaTeXRecoveryTooling(parsed)
            syntax[url] = .init(source: text, parser: parser, recovery: recovery, editing: .init(source: text, syntax: parsed))
            return recovery.diagnostics
        }
        let parsed = parser.parse(text)
        let recovery = LaTeXRecoveryTooling(parsed)
        syntax[url] = .init(source: text, parser: parser, recovery: recovery, editing: .init(source: text, syntax: parsed))
        return recovery.diagnostics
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
    private func fileURL(_ value: Any?, resolveSymlinks: Bool = true) throws -> URL {
        guard let value = value as? String, let url = URL(string: value), url.isFileURL,
              url.host == nil || url.host == "" || url.host == "localhost", url.path.hasPrefix("/") else { throw Invalid.params }
        return resolveSymlinks ? url.standardizedFileURL.resolvingSymlinksInPath() : url.standardizedFileURL
    }
    private func position(_ value: Any?, text: String) throws -> Int {
        let item = try object(value)
        guard let line = integer(item["line"]), let character = integer(item["character"]),
              line >= 0, character >= 0,
              let offset = SourceLineMap(text).offset(of: .init(line: line, character: character)) else { throw Invalid.params }
        let units = Array(text.utf16)
        if offset > 0 && offset < units.count,
           (0xD800...0xDBFF).contains(units[offset - 1]), (0xDC00...0xDFFF).contains(units[offset]) {
            throw Invalid.params
        }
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
