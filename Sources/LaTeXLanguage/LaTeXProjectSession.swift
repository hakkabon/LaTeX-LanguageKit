import Foundation
import IncrementalParsing
import LanguageTooling

/// Literal include and label policy shared by editor and command-line clients.
/// File loading and open-buffer precedence belong to the host.
public actor LaTeXProjectSession {
    struct Command: Sendable {
        let name: String
        let value: String
        let range: Range<Int>
    }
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
        private let includes: [URL: [Int: Target]]

        fileprivate init(sources: [URL: String], diagnostics: [URL: [LanguageProviderDiagnostic]],
                         reused: Int, commands: [URL: [Command]],
                         definitions: [String: [Target]], includes: [URL: [Int: Target]]) {
            self.sources = sources
            self.diagnostics = diagnostics
            reusedDocuments = reused
            self.commands = commands
            self.definitions = definitions
            self.includes = includes
        }

        public func definition(in url: URL, at offset: Int) -> Target? {
            guard let command = commands[url]?.first(where: { $0.range.contains(offset) }) else { return nil }
            if let target = includes[url]?[command.range.lowerBound] { return target }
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
                let targets = definitions[command.value] ?? []
                if command.name == "\\ref" && targets.count != 1 {
                    issue(targets.isEmpty ? "Unresolved reference ‘\(command.value)’" : "Ambiguous reference ‘\(command.value)’",
                          url: url, range: command.range)
                } else if command.name == "\\label" && targets.count > 1 {
                    issue("Duplicate label ‘\(command.value)’", url: url, range: command.range)
                }
            }
        }
        cache.removeAll(keepingCapacity: true)
        for (url, text) in sources { cache[url] = (text, facts[url] ?? []) }
        return Analysis(sources: sources, diagnostics: diagnostics, reused: reused,
                        commands: facts, definitions: definitions, includes: includes)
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
                guard ["\\input", "\\include", "\\label", "\\ref"].contains(node.display) else { continue }
                var j = i + 1
                while j < nodes.count, case .text = nodes[j].kind,
                      nodes[j].display.allSatisfy(\.isWhitespace) { j += 1 }
                guard j < nodes.count, case .open("group") = nodes[j].kind else { continue }
                let start = nodes[j].range.upperBound
                j += 1
                while j < nodes.count, case .text = nodes[j].kind { j += 1 }
                guard j < nodes.count, case .close("group") = nodes[j].kind,
                      !nodes[j].range.isEmpty else { continue }
                let range = start..<nodes[j].range.lowerBound
                let value = text.substring(with: NSRange(range))
                guard !value.isEmpty, !value.contains(where: { $0.isWhitespace || "\\%#".contains($0) }) else { continue }
                commands.append(.init(name: node.display, value: value, range: range))
            default: break
            }
        }
        return commands
    }

}
