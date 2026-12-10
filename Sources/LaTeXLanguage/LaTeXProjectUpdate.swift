import Foundation
import BibTeXLanguage
import IncrementalParsing
import LanguageTooling

/// Staging area: throwing loaders, source limits and cancellation cannot modify
/// the last committed project. The shared index owns postings and reverse edges;
/// this producer owns TeX's project-global label/citation visibility.
struct LaTeXProjectUpdate {
    typealias Session = LaTeXProjectSession
    let previous: Session.State
    let root: URL
    let source: String
    let overlays: [URL: String]
    let changedFiles: Set<URL>?

    func run(load: @Sendable (URL) throws -> String?) throws -> Session.State {
        let old = previous.root == root ? previous : Session.State()
        let before = old.analysis
        func canonical(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }
        // Preserve the caller's root spelling, but collapse include aliases back
        // to it so an include cycle cannot load a second copy of the root.
        func fileKey(_ url: URL) -> URL { canonical(url) == canonical(root) ? root : canonical(url) }
        var aliases: [URL: URL] = [:]
        aliases[root.standardizedFileURL] = root
        aliases[canonical(root)] = root
        var buffers: [URL: String] = [:]
        for url in overlays.keys.sorted(by: { $0.absoluteString < $1.absoluteString }) {
            let key = fileKey(url)
            aliases[url.standardizedFileURL] = key
            buffers[key] = overlays[url]
        }
        let dirty = changedFiles.map { Set($0.map(fileKey)) }
        let known = Set(before?.sources.keys.map { $0 } ?? [])
            .union(before?.dependencies.values.flatMap { $0 } ?? [])
        var attempted: Set<URL> = [root], fetched = [root: source], loaded: Set<URL> = []
        func fetch(_ url: URL) throws -> String? {
            try Task.checkCancellation()
            if attempted.contains(url) { return fetched[url] }
            attempted.insert(url)
            let body: String?
            if let overlay = buffers[url] { body = overlay }
            else if let dirty, !dirty.contains(url), !old.overlays.contains(url), known.contains(url) {
                // A known missing file is a cached dependency too. A watcher
                // creation event, full rescan or new edge will retry its loader.
                body = before?.sources[url]
            } else {
                loaded.insert(url)
                body = try load(url)
            }
            fetched[url] = body
            return body
        }
        var sources: [URL: String] = [:], facts: [URL: Session.Facts] = [:]
        var bibliographies: [URL: BibTeXAnalysis] = [:]
        var edges: [URL: Set<URL>] = [:], includes: [URL: [Int: Session.Target]] = [:]
        var baseIssues: [URL: [LanguageProviderDiagnostic]] = [:]
        var parsed: Set<URL> = [], reused: Set<URL> = [], active: Set<URL> = []
        var bytes = 0, complete = true
        func issue(_ message: String, url: URL, range: Range<Int>) {
            baseIssues[url, default: []].append(.init(severity: .warning, message: message, range: .init(range.lowerBound, range.upperBound)))
        }
        func addSource(_ text: String, at url: URL) throws {
            guard sources[url] == nil else { return }
            bytes += text.utf8.count
            guard sources.count < 100, bytes <= 8 * 1024 * 1024 else { throw Session.ProjectError.sourceLimitExceeded }
            sources[url] = text
        }
        func unchanged(_ url: URL, _ text: String) -> Bool { before?.sources[url]?.utf8.elementsEqual(text.utf8) == true }
        func visit(_ url: URL, _ text: String) throws {
            try Task.checkCancellation()
            guard bibliographies[url] == nil else { throw Session.ProjectError.conflictingFileKinds(url) }
            guard facts[url] == nil else { return }
            try addSource(text, at: url)
            active.insert(url)
            defer { active.remove(url) }
            let document: Session.Facts
            if unchanged(url, text), let cached = old.facts[url] { document = cached; reused.insert(url) }
            else {
                let result = try Session.commandFacts(in: text)
                document = .init(commands: result.commands, syntaxComplete: result.syntaxComplete)
                parsed.insert(url)
            }
            facts[url] = document
            complete = complete && document.syntaxComplete
            for command in document.commands {
                let bib = Session.bibliographyCommands.contains(command.name)
                guard bib || ["\\input", "\\include"].contains(command.name) else { continue }
                var path = command.value
                if (path as NSString).pathExtension.isEmpty { path += bib ? ".bib" : ".tex" }
                let literal = url.deletingLastPathComponent().appendingPathComponent(path).standardizedFileURL
                let child = fileKey(literal)
                // Keep the literal edge as well as its resolved target. A
                // symlink-retarget event names the alias, not the old target.
                edges[url, default: []].formUnion([literal, child])
                aliases[literal] = child
                guard let body = try fetch(child) else {
                    complete = false
                    issue("Cannot read \(bib ? "bibliography" : "included file") ‘\(command.value)’", url: url, range: command.range)
                    continue
                }
                includes[url, default: [:]][command.range.lowerBound] = .init(url: child, range: 0..<0, source: body)
                if bib {
                    guard facts[child] == nil else { throw Session.ProjectError.conflictingFileKinds(child) }
                    guard bibliographies[child] == nil else { continue }
                    try addSource(body, at: child)
                    let result: BibTeXAnalysis
                    if unchanged(child, body), let cached = old.bibliographies[child] { result = cached; reused.insert(child) }
                    else { result = try BibTeXParser().parse(body); parsed.insert(child) }
                    bibliographies[child] = result
                    baseIssues[child] = result.diagnostics
                    complete = complete && result.recoveryEdits.isEmpty
                } else if active.contains(child) {
                    complete = false
                    issue("Include cycle through ‘\(command.value)’", url: url, range: command.range)
                } else { try visit(child, body) }
            }
        }
        try visit(root, source)

        let removed = Set(before?.sources.keys.map { $0 } ?? []).subtracting(sources.keys)
        let changed = Set(sources.keys.filter { !unchanged($0, sources[$0]!) })
        var index = before?.index ?? PersistentSemanticIndex()
        var declarationKeys: Set<String> = []
        var indexed: Set<URL> = []
        // Source facts carry unresolved references as well as declarations.
        // Adding a declaration can therefore invalidate previously unresolved
        // users without rescanning all project commands.
        func declarations(_ record: SemanticIndexDocument?) -> Set<String> {
            Set((record?.occurrences ?? []).filter { $0.role == .declaration }.map(\.symbol))
        }
        for url in removed {
            let uri = ToolingDocumentURI(url.absoluteString)
            declarationKeys.formUnion(declarations(index.documents[uri]))
            index.remove(uri)
        }
        for url in sources.keys.sorted(by: { $0.absoluteString < $1.absoluteString }) {
            let uri = ToolingDocumentURI(url.absoluteString)
            let dependencies = Set((edges[url] ?? []).map { ToolingDocumentURI($0.absoluteString) })
            let languageID = bibliographies[url] == nil ? "latex" : "bibtex"
            if !changed.contains(url), index.documents[uri]?.dependencies == dependencies,
               index.documents[uri]?.input.languageID == languageID { continue }
            declarationKeys.formUnion(declarations(index.documents[uri]))
            var occurrences: [ProjectSymbolOccurrence] = []
            for command in facts[url]?.commands ?? [] {
                let citation = Session.citationCommands.contains(command.name)
                guard citation || ["\\ref", "\\label"].contains(command.name),
                      !(command.name == "\\nocite" && command.value == "*") else { continue }
                occurrences.append(.init(symbol: Session.symbol(command.value, citation: citation),
                    range: .init(command.range.lowerBound, command.range.upperBound), role: command.name == "\\label" ? .declaration : .reference))
            }
            for entry in bibliographies[url]?.entries ?? [] {
                occurrences.append(.init(symbol: Session.symbol(entry.key, citation: true), range: entry.keyRange, role: .declaration))
            }
            // These records contain unbound literal occurrences, not resolved
            // symbol IDs. The producer version covers CST projection policy;
            // root identity prevents reuse across different visibility closures.
            let input = SemanticIndexInput(languageID: languageID,
                artifact: .init(id: "latex.literal-project", revision: 1, fingerprint: "literal-cst-v1"),
                producerVersion: "1", bindingFingerprint: root.absoluteString, source: sources[url]!)
            let record = SemanticIndexDocument(input: input, occurrences: occurrences, dependencies: dependencies)
            try index.replace(record, at: uri)
            declarationKeys.formUnion(declarations(record))
            indexed.insert(url)
        }
        var definitions = before?.definitions ?? [:], citations = before?.citations ?? [:]
        var changedKeys: Set<String> = []
        struct Location: Hashable { let url: URL; let range: Range<Int> }
        for key in declarationKeys {
            let citation = key.hasPrefix("latex.citation:")
            let name = String(key.dropFirst(citation ? "latex.citation:".count : "latex.label:".count))
            let previousTargets = (citation ? citations[name] : definitions[name]) ?? []
            let targets = index.occurrences(of: key).flatMap { uri, items -> [Session.Target] in
                guard let file = URL(string: uri.rawValue), let text = sources[file] else { return [] }
                return items.filter { $0.role == .declaration }.map { .init(url: file, range: $0.range.lowerBound..<$0.range.upperBound, source: text) }
            }.sorted { ($0.url.absoluteString, $0.range.lowerBound) < ($1.url.absoluteString, $1.range.lowerBound) }
            if Set(previousTargets.map { Location(url: $0.url, range: $0.range) }) != Set(targets.map { Location(url: $0.url, range: $0.range) }) { changedKeys.insert(key) }
            if citation { citations[name] = targets.isEmpty ? nil : targets }
            else { definitions[name] = targets.isEmpty ? nil : targets }
        }
        var rebound = changed.union(indexed)
        for key in changedKeys {
            let users = Set(index.occurrences(of: key).keys).union(before?.index.occurrences(of: key).keys.map { $0 } ?? [])
            rebound.formUnion(users.compactMap { URL(string: $0.rawValue) })
        }
        rebound.formIntersection(sources.keys)
        var bindingIssues = (before?.bindingDiagnostics ?? [:]).filter { sources[$0.key] != nil }
        for url in rebound {
            var issues: [LanguageProviderDiagnostic] = []
            func bindingIssue(_ message: String, _ range: Range<Int>) {
                issues.append(.init(severity: .warning, message: message, range: .init(range.lowerBound, range.upperBound)))
            }
            for command in facts[url]?.commands ?? [] {
                if Session.citationCommands.contains(command.name), !(command.name == "\\nocite" && command.value == "*") {
                    let count = citations[command.value]?.count ?? 0
                    if count != 1 { bindingIssue("\(count == 0 ? "Unresolved" : "Ambiguous") citation ‘\(command.value)’", command.range) }
                }
                let count = definitions[command.value]?.count ?? 0
                if command.name == "\\ref", count != 1 { bindingIssue("\(count == 0 ? "Unresolved" : "Ambiguous") reference ‘\(command.value)’", command.range) }
                else if command.name == "\\label", count > 1 { bindingIssue("Duplicate label ‘\(command.value)’", command.range) }
            }
            for entry in bibliographies[url]?.entries ?? [] where (citations[entry.key]?.count ?? 0) > 1 {
                if !(baseIssues[url] ?? []).contains(where: { $0.message.contains("Duplicate bibliography key") && $0.range.location == entry.keyRange.location }) {
                    bindingIssue("Duplicate bibliography key ‘\(entry.key)’", entry.keyRange.lowerBound..<entry.keyRange.upperBound)
                }
            }
            bindingIssues[url] = issues
        }
        var diagnostics = baseIssues
        for (url, issues) in bindingIssues where !issues.isEmpty { diagnostics[url, default: []] += issues }
        let kindChanges = indexed.filter { url in
            let uri = ToolingDocumentURI(url.absoluteString)
            return before?.index.documents[uri]?.input.languageID != index.documents[uri]?.input.languageID
        }
        let invalidated = changed.union(removed).union(kindChanges)
        let uris = Set(invalidated.map { ToolingDocumentURI($0.absoluteString) })
        let affected = index.affectedDocuments(by: uris).union(before?.index.affectedDocuments(by: uris) ?? [])
        let metrics = Session.UpdateMetrics(loadedFiles: loaded, reparsedDocuments: parsed, reindexedDocuments: indexed,
            reboundDocuments: rebound, removedDocuments: removed, dependencyAffectedDocuments: Set(affected.compactMap { URL(string: $0.rawValue) }).intersection(sources.keys))
        let analysis = Session.Analysis(sources: sources, diagnostics: diagnostics, reused: reused.count,
            complete: complete, metrics: metrics, dependencies: edges, aliases: aliases, index: index, bindingDiagnostics: bindingIssues,
            commands: facts.mapValues(\.commands), definitions: definitions, citations: citations, includes: includes)
        return .init(root: root, analysis: analysis, facts: facts, bibliographies: bibliographies, overlays: Set(buffers.keys))
    }
}
