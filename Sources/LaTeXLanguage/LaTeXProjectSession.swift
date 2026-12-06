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
    private var cache: [URL: (source: String, commands: [Command])] = [:]

    public struct Target: Equatable, Sendable {
        public let url: URL
        public let range: Range<Int>
        public let source: String
    }

    public struct Analysis: Sendable {
        public let sources: [URL: String]
        public let diagnostics: [URL: [LanguageProviderDiagnostic]]
        public let reusedDocuments: Int
        private let commands: [URL: [Command]]
        private let definitions: [String: [Target]]
        private let citations: [String: [Target]]
        private let includes: [URL: [Int: Target]]

        fileprivate init(sources: [URL: String], diagnostics: [URL: [LanguageProviderDiagnostic]],
                         reused: Int, commands: [URL: [Command]],
                         definitions: [String: [Target]], citations: [String: [Target]], includes: [URL: [Int: Target]]) {
            self.sources = sources
            self.diagnostics = diagnostics
            reusedDocuments = reused
            self.commands = commands
            self.definitions = definitions
            self.citations = citations
            self.includes = includes
        }

        public func definition(in url: URL, at offset: Int) -> Target? {
            guard let command = commands[url]?.first(where: { $0.range.contains(offset) }) else { return nil }
            if let target = includes[url]?[command.range.lowerBound] { return target }
            if LaTeXProjectSession.citationCommands.contains(command.name) {
                let targets = citations[command.value] ?? []
                return targets.count == 1 ? targets[0] : nil
            }
            guard ["\\label", "\\ref"].contains(command.name),
                  let targets = definitions[command.value], targets.count == 1 else { return nil }
            return targets[0]
        }
    }

    public init() {}

    /// Rebuild bindings atomically from current sources, reusing command facts
    /// for unchanged files. A back edge is reported at the include command.
    public func analyze(root: URL, source: String, overlays: [URL: String],
                        load: @Sendable (URL) throws -> String?) throws -> Analysis {
        var sources: [URL: String] = [:]
        var facts: [URL: [Command]] = [:]
        var diagnostics: [URL: [LanguageProviderDiagnostic]] = [:]
        var definitions: [String: [Target]] = [:]
        var includes: [URL: [Int: Target]] = [:]
        var citations: [String: [Target]] = [:]
        var bibliographies = Set<URL>()
        var nextBibliographyCache: [URL: (source: String, analysis: BibTeXAnalysis)] = [:]
        var active = Set<URL>()
        var reused = 0
        var bytes = 0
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
            if let cached = cache[url], cached.source == text {
                commands = cached.commands
                reused += 1
            } else {
                commands = try Self.commands(in: text)
            }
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
                        issue("Cannot read bibliography ‘\(command.value)’", url: url, range: command.range)
                        continue
                    }
                    includes[url, default: [:]][command.range.lowerBound] = .init(url: child, range: 0..<0, source: body)
                    guard bibliographies.insert(child).inserted else { continue }
                    bytes += body.utf8.count
                    guard sources.count < 100, bytes <= 8 * 1024 * 1024 else { throw ProjectError.sourceLimitExceeded }
                    sources[child] = body
                    let bibliography: BibTeXAnalysis
                    if let cached = bibliographyCache[child], cached.source == body {
                        bibliography = cached.analysis
                        reused += 1
                    } else {
                        if bibliographyParser == nil { bibliographyParser = try BibTeXParser() }
                        bibliography = bibliographyParser!.parse(body)
                    }
                    nextBibliographyCache[child] = (body, bibliography)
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
        for (url, commands) in facts { cache[url] = (sources[url]!, commands) }
        return Analysis(sources: sources, diagnostics: diagnostics, reused: reused,
                        commands: facts, definitions: definitions, citations: citations, includes: includes)
    }

    public enum ProjectError: Error { case sourceLimitExceeded }
    static func commands(in source: String) throws -> [Command] {
        var parser = try LaTeXParser()
        let nodes = parser.parse(source).nodes
        let text = source as NSString
        var literal: String?
        var commands: [Command] = []
        for i in nodes.indices {
            let node = nodes[i]
            switch node.kind {
            case .open(let name) where name == "env:verbatim" || name == "env:verbatim*":
                literal = name
            case .close(let name) where name == literal:
                literal = nil
            case .text where literal == nil:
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
        return commands
    }

}
