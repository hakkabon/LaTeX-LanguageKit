import Foundation
import BibTeXLanguage
import IncrementalParsing
import LanguageTooling

/// Literal include, bibliography, label and citation policy shared by editor and command-line clients.
/// File loading and open-buffer precedence belong to the host.
public actor LaTeXProjectSession {
    struct Command: Sendable {
        let name: String
        let value: String
        let range: Range<Int>
    }
    private var bibliographyParser: BibTeXParser?
    private var bibliographyCache: [URL: (source: String, analysis: BibTeXAnalysis)] = [:]
    private static let citationCommands: Set<String> = ["\\cite", "\\citep", "\\citet", "\\autocite", "\\textcite", "\\parencite", "\\nocite"]
    private static let bibliographyCommands: Set<String> = ["\\bibliography", "\\addbibresource"]
    private var cache: [URL: (source: String, commands: [Command], syntaxComplete: Bool)] = [:]

    public struct Target: Equatable, Sendable {
        public let url: URL
        public let range: Range<Int>
        public let source: String
    }

    public struct Analysis: Sendable {
        public let sources: [URL: String]
        public let diagnostics: [URL: [LanguageProviderDiagnostic]]
        public let reusedDocuments: Int
        /// False for missing dependencies or incomplete source constructs.
        public let isComplete: Bool
        private let commands: [URL: [Command]]
        private let definitions: [String: [Target]]
        private let citations: [String: [Target]]
        private let includes: [URL: [Int: Target]]

        fileprivate init(sources: [URL: String], diagnostics: [URL: [LanguageProviderDiagnostic]],
                         reused: Int, complete: Bool, commands: [URL: [Command]],
                         definitions: [String: [Target]], citations: [String: [Target]], includes: [URL: [Int: Target]]) {
            self.sources = sources
            self.diagnostics = diagnostics
            reusedDocuments = reused
            isComplete = complete
            self.commands = commands
            self.definitions = definitions
            self.citations = citations
            self.includes = includes
        }

        /// Candidate names come from the same include/bibliography closure as
        /// definitions and rename. Ambiguous keys are never suggested as resolved.
        public func completionKeys(citation: Bool) -> [String] {
            (citation ? citations : definitions).filter { $0.value.count == 1 }.keys.sorted()
        }
        public func hover(in url: URL, at offset: Int) -> ToolingHover? {
            guard let binding = binding(in: url, at: offset) else { return nil }
            return .init(contents: "\(binding.citation ? "Citation" : "Label") \(binding.name) — \(binding.declaration.url.lastPathComponent)",
                range: SourceLineMap(binding.occurrence.source).toolingRange(.init(binding.occurrence.range.lowerBound, binding.occurrence.range.upperBound)))
        }
        public func semanticTokens(in url: URL) -> [LanguageProviderToken] {
            var result: [LanguageProviderToken] = (commands[url] ?? []).compactMap { command in
                guard command.name == "\\label" || command.name == "\\ref" || LaTeXProjectSession.citationCommands.contains(command.name) else { return nil }
                return .init(range: .init(command.range.lowerBound, command.range.upperBound), classification: "variable",
                             modifiers: command.name == "\\label" ? ["declaration"] : [])
            }
            for targets in citations.values {
                for target in targets where target.url == url {
                    result.append(.init(range: .init(target.range.lowerBound, target.range.upperBound), classification: "variable", modifiers: ["declaration"]))
                }
            }
            return result
        }

        public func definition(in url: URL, at offset: Int) -> Target? {
            if let command = commands[url]?.first(where: { $0.range.contains(offset) }),
               let target = includes[url]?[command.range.lowerBound] { return target }
            return binding(in: url, at: offset)?.declaration
        }

        private struct Binding {
            let name: String
            let citation: Bool
            let occurrence: Target
            let declaration: Target
        }
        private func binding(in url: URL, at offset: Int) -> Binding? {
            if let command = commands[url]?.first(where: { $0.range.contains(offset) }) {
                let citation = LaTeXProjectSession.citationCommands.contains(command.name)
                guard citation || ["\\label", "\\ref"].contains(command.name),
                      !(command.name == "\\nocite" && command.value == "*") else { return nil }
                let targets = (citation ? citations : definitions)[command.value] ?? []
                guard targets.count == 1, let source = sources[url] else { return nil }
                return .init(name: command.value, citation: citation,
                    occurrence: .init(url: url, range: command.range, source: source), declaration: targets[0])
            }
            // Bibliography entry keys are declarations, not TeX commands.
            for (name, targets) in citations where targets.count == 1 {
                if let target = targets.first, target.url == url, target.range.contains(offset) {
                    return .init(name: name, citation: true, occurrence: target, declaration: target)
                }
            }
            return nil
        }

        public func prepareRename(in url: URL, at offset: Int) -> ToolingRenameTarget? {
            guard let binding = binding(in: url, at: offset) else { return nil }
            let range = binding.occurrence.range
            return .init(range: SourceLineMap(binding.occurrence.source).toolingRange(
                .init(location: range.lowerBound, length: range.count)), placeholder: binding.name)
        }

        public func references(in url: URL, at offset: Int, includeDeclaration: Bool = true) -> [Target] {
            guard let binding = binding(in: url, at: offset) else { return [] }
            var result: [Target] = []
            for (file, facts) in commands {
                for command in facts where command.value == binding.name {
                    let eligible = binding.citation
                        ? LaTeXProjectSession.citationCommands.contains(command.name)
                            && !(command.name == "\\nocite" && command.value == "*")
                        : command.name == "\\ref"
                    if eligible, let source = sources[file] {
                        result.append(.init(url: file, range: command.range, source: source))
                    }
                }
            }
            if includeDeclaration { result.append(binding.declaration) }
            return result.sorted {
                $0.url.path == $1.url.path ? $0.range.lowerBound < $1.range.lowerBound : $0.url.path < $1.url.path
            }
        }

        /// Literal keys in the loaded include/bibliography closure only. Never
        /// edit verbatim examples, include paths or the other key
        /// namespace. A missing file makes the operation incomplete and unsafe.
        public func rename(in url: URL, at offset: Int, to newName: String) throws -> ToolingWorkspaceEdit {
            guard isComplete else { throw ToolingRenameError("Complete source constructs and load included/bibliography files before renaming") }
            guard let binding = binding(in: url, at: offset) else {
                throw ToolingRenameError("No unambiguous LaTeX label or citation key at this position")
            }
            guard !newName.isEmpty,
                  newName.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_:.-".contains($0)) }) else {
                throw ToolingRenameError("Use a literal key containing letters, digits or _:.-")
            }
            if newName != binding.name {
                let declarations = binding.citation ? citations : definitions
                guard declarations[newName] == nil else { throw ToolingRenameError("That key already has a declaration") }
                for facts in commands.values {
                    let captures = facts.contains { command in
                        command.value == newName && (binding.citation
                            ? LaTeXProjectSession.citationCommands.contains(command.name)
                            : command.name == "\\ref")
                    }
                    guard !captures else { throw ToolingRenameError("The new key would capture an unresolved reference") }
                }
            }
            var changes: [ToolingDocumentURI: [ToolingTextEdit]] = [:]
            for target in references(in: url, at: offset) {
                changes[.init(target.url.absoluteString), default: []].append(.init(
                    range: .init(location: target.range.lowerBound, length: target.range.count), replacement: newName))
            }
            return .init(changes: changes)
        }

    }

    public init() {}

    /// Rebuild bindings atomically from current sources, reusing command facts
    /// for unchanged files. A back edge is reported at the include command.
    public func analyze(root: URL, source: String, overlays: [URL: String],
                        load: @Sendable (URL) throws -> String?) throws -> Analysis {
        var sources: [URL: String] = [:]
        var facts: [URL: [Command]] = [:]
        var syntaxComplete: [URL: Bool] = [:]
        var diagnostics: [URL: [LanguageProviderDiagnostic]] = [:]
        var definitions: [String: [Target]] = [:]
        var includes: [URL: [Int: Target]] = [:]
        var citations: [String: [Target]] = [:]
        var bibliographies = Set<URL>()
        var nextBibliographyCache: [URL: (source: String, analysis: BibTeXAnalysis)] = [:]
        var active = Set<URL>()
        var reused = 0
        var bytes = 0
        var complete = true
        func issue(_ message: String, url: URL, range: Range<Int>) {
            diagnostics[url, default: []].append(.init(severity: .warning, message: message,
                range: .init(location: range.lowerBound, length: range.count)))
        }
        func visit(_ url: URL, _ text: String) throws {
            guard sources[url] == nil else { return }
            bytes += text.utf8.count
            guard sources.count < 100, bytes <= 8 * 1024 * 1024 else {
                throw ProjectError.sourceLimitExceeded
            }
            sources[url] = text
            active.insert(url)
            defer { active.remove(url) }
            let commands: [Command]
            if let cached = cache[url], cached.source.utf8.elementsEqual(text.utf8) {
                commands = cached.commands
                syntaxComplete[url] = cached.syntaxComplete
                reused += 1
            } else {
                let parsed = try Self.commandFacts(in: text)
                commands = parsed.commands
                syntaxComplete[url] = parsed.syntaxComplete
            }
            complete = complete && syntaxComplete[url] == true
            facts[url] = commands
            for command in commands {
                if command.name == "\\label" {
                    definitions[command.value, default: []].append(.init(url: url, range: command.range, source: text))
                } else if Self.bibliographyCommands.contains(command.name) {
                    var path = command.value
                    if (path as NSString).pathExtension.isEmpty { path += ".bib" }
                    let child = url.deletingLastPathComponent().appendingPathComponent(path)
                        .standardizedFileURL.resolvingSymlinksInPath()
                    guard let body = try overlays[child] ?? load(child) else {
                        complete = false
                        issue("Cannot read bibliography ‘\(command.value)’", url: url, range: command.range)
                        continue
                    }
                    includes[url, default: [:]][command.range.lowerBound] = .init(url: child, range: 0..<0, source: body)
                    guard bibliographies.insert(child).inserted else { continue }
                    bytes += body.utf8.count
                    guard sources.count < 100, bytes <= 8 * 1024 * 1024 else { throw ProjectError.sourceLimitExceeded }
                    sources[child] = body
                    let bibliography: BibTeXAnalysis
                    if let cached = bibliographyCache[child], cached.source.utf8.elementsEqual(body.utf8) {
                        bibliography = cached.analysis
                        reused += 1
                    } else {
                        if bibliographyParser == nil { bibliographyParser = try BibTeXParser() }
                        bibliography = bibliographyParser!.parse(body)
                    }
                    nextBibliographyCache[child] = (body, bibliography)
                    complete = complete && bibliography.recoveryEdits.isEmpty
                    diagnostics[child] = bibliography.diagnostics
                    for entry in bibliography.entries {
                        citations[entry.key, default: []].append(.init(url: child,
                            range: entry.keyRange.location..<(entry.keyRange.location + entry.keyRange.length), source: body))
                    }
                } else if ["\\input", "\\include"].contains(command.name) {
                    var path = command.value
                    if (path as NSString).pathExtension.isEmpty { path += ".tex" }
                    let child = url.deletingLastPathComponent().appendingPathComponent(path)
                        .standardizedFileURL.resolvingSymlinksInPath()
                    guard let body = try overlays[child] ?? load(child) else {
                        complete = false
                        issue("Cannot read included file ‘\(command.value)’", url: url, range: command.range)
                        continue
                    }
                    includes[url, default: [:]][command.range.lowerBound] = .init(url: child, range: 0..<0, source: body)
                    if active.contains(child) {
                        issue("Include cycle through ‘\(command.value)’", url: url, range: command.range)
                    } else {
                        try visit(child, body)
                    }
                }
            }
        }
        try visit(root, source)
        for url in facts.keys.sorted(by: { $0.path < $1.path }) {
            for command in facts[url] ?? [] {
                if Self.citationCommands.contains(command.name), !(command.name == "\\nocite" && command.value == "*") {
                    let targets = citations[command.value] ?? []
                    if targets.count != 1 {
                        issue(targets.isEmpty ? "Unresolved citation ‘\(command.value)’" : "Ambiguous citation ‘\(command.value)’",
                              url: url, range: command.range)
                    }
                }
                let targets = definitions[command.value] ?? []
                if command.name == "\\ref" && targets.count != 1 {
                    issue(targets.isEmpty ? "Unresolved reference ‘\(command.value)’" : "Ambiguous reference ‘\(command.value)’",
                          url: url, range: command.range)
                } else if command.name == "\\label" && targets.count > 1 {
                    issue("Duplicate label ‘\(command.value)’", url: url, range: command.range)
                }
            }
        }
        // Duplicate keys across distinct bibliography files are ambiguous too.
        for key in citations.keys.sorted() {
            let targets = citations[key]!
            guard targets.count > 1 else { continue }
            for target in targets {
                if !(diagnostics[target.url] ?? []).contains(where: { $0.message.contains("Duplicate bibliography key") && $0.range.location == target.range.lowerBound }) {
                    issue("Duplicate bibliography key ‘\(key)’", url: target.url, range: target.range)
                }
            }
        }
        bibliographyCache = nextBibliographyCache
        cache.removeAll(keepingCapacity: true)
        for (url, commands) in facts { cache[url] = (sources[url]!, commands, syntaxComplete[url] == true) }
        return Analysis(sources: sources, diagnostics: diagnostics, reused: reused, complete: complete,
                        commands: facts, definitions: definitions, citations: citations, includes: includes)
    }

    public enum ProjectError: Error { case sourceLimitExceeded }
    static func commands(in source: String) throws -> [Command] {
        try commandFacts(in: source).commands
    }

    private static func commandFacts(in source: String) throws -> (commands: [Command], syntaxComplete: Bool) {
        var parser = try LaTeXParser()
        let syntax = parser.parse(source)
        let nodes = syntax.nodes
        let text = source as NSString
        var literal: String?
        var commands: [Command] = []
        var literalEnd = 0
        for i in nodes.indices {
            let node = nodes[i]
            if node.range.lowerBound < literalEnd { continue }
            switch node.kind {
            case .open(let name) where name == "env:verbatim" || name == "env:verbatim*":
                literal = name
            case .close(let name) where name == literal:
                literal = nil
            case .text where literal == nil:
                if ["\\url", "\\path"].contains(node.display) {
                    var j = i + 1
                    while j < nodes.count, case .text = nodes[j].kind,
                          nodes[j].display.allSatisfy(\.isWhitespace) { j += 1 }
                    if j < nodes.count, case .open("group") = nodes[j].kind {
                        // URL/path contents have literal catcodes. Use balanced
                        // CST boundaries, not a regex that stops at nested braces.
                        var depth = 0
                        while j < nodes.count {
                            switch nodes[j].kind {
                            case .open: depth += 1
                            case .close: depth -= 1
                            default: break
                            }
                            if depth == 0 { literalEnd = nodes[j].range.upperBound; break }
                            j += 1
                        }
                    }
                    continue
                }
                let citation = citationCommands.contains(node.display)
                let bibliography = bibliographyCommands.contains(node.display)
                guard citation || bibliography || ["\\input", "\\include", "\\label", "\\ref"].contains(node.display) else { continue }
                var j = i + 1
                while j < nodes.count, case .text = nodes[j].kind,
                      nodes[j].display.allSatisfy(\.isWhitespace) { j += 1 }
                // Optional notes and resource options remain CST text. Skip them
                // only before the required, balanced key group.
                if citation || bibliography {
                    var brackets = 0
                    var valid = true
                    while j < nodes.count {
                        if case .open("group") = nodes[j].kind, brackets == 0 { break }
                        if case .text = nodes[j].kind {
                            for character in nodes[j].display {
                                if character == "[" { brackets += 1 }
                                else if character == "]", brackets > 0 { brackets -= 1 }
                                else if brackets == 0, !character.isWhitespace, character != "*" { valid = false }
                            }
                        } else if brackets == 0 { valid = false }
                        if !valid { break }
                        j += 1
                    }
                    guard valid, brackets == 0 else { continue }
                }
                guard j < nodes.count, case .open("group") = nodes[j].kind else { continue }
                let start = nodes[j].range.upperBound
                j += 1
                while j < nodes.count, case .text = nodes[j].kind { j += 1 }
                guard j < nodes.count, case .close("group") = nodes[j].kind,
                      !nodes[j].range.isEmpty else { continue }
                let range = start..<nodes[j].range.lowerBound
                let value = text.substring(with: NSRange(range))
                if citation || node.display == "\\bibliography" {
                    // Preserve each key's UTF-16 range for multi-citation navigation.
                    var cursor = range.lowerBound
                    for component in value.components(separatedBy: ",") {
                        let trimmed = component.trimmingCharacters(in: .whitespacesAndNewlines)
                        let componentText = component as NSString
                        if !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace || "\\%#".contains($0) }) {
                            let local = componentText.range(of: trimmed)
                            let start = cursor + local.location
                            commands.append(.init(name: node.display, value: trimmed, range: start..<(start + local.length)))
                        }
                        cursor += componentText.length + 1
                    }
                } else {
                    guard !value.isEmpty, !value.contains(where: { $0.isWhitespace || "\\%#".contains($0) }) else { continue }
                    commands.append(.init(name: node.display, value: value, range: range))
                }
            default: break
            }
        }
        return (commands, syntax.recovery.events.isEmpty)
    }

}
