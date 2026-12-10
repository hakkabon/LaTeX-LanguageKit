import Foundation
import IncrementalParsing
import LanguageTooling

extension LaTeXProjectSession {
    public struct Target: Equatable, Sendable {
        public let url: URL
        public let range: Range<Int>
        public let source: String
    }

    public struct Analysis: Sendable {
        public let sources: [URL: String]
        public let diagnostics: [URL: [LanguageProviderDiagnostic]]
        public let reusedDocuments: Int
        public let updateMetrics: UpdateMetrics
        /// Direct include/bibliography edges, including currently missing files.
        public let dependencies: [URL: Set<URL>]
        let aliases: [URL: URL]
        let index: PersistentSemanticIndex
        let bindingDiagnostics: [URL: [LanguageProviderDiagnostic]]
        /// False for missing dependencies or incomplete source constructs.
        public let isComplete: Bool
        let commands: [URL: [Command]]
        let definitions: [String: [Target]]
        let citations: [String: [Target]]
        let includes: [URL: [Int: Target]]

        init(sources: [URL: String], diagnostics: [URL: [LanguageProviderDiagnostic]],
                         reused: Int, complete: Bool, metrics: UpdateMetrics,
                        dependencies: [URL: Set<URL>], aliases: [URL: URL], index: PersistentSemanticIndex,
                        bindingDiagnostics: [URL: [LanguageProviderDiagnostic]], commands: [URL: [Command]],
                         definitions: [String: [Target]], citations: [String: [Target]], includes: [URL: [Int: Target]]) {
            self.sources = sources
            self.diagnostics = diagnostics
            reusedDocuments = reused
            updateMetrics = metrics
            self.dependencies = dependencies
            self.aliases = aliases
            self.index = index
            self.bindingDiagnostics = bindingDiagnostics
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
        public var trackedFiles: Set<URL> {
            Set(sources.keys).union(dependencies.values.flatMap { $0 })
        }
        public func semanticTokens(in url: URL) -> [LanguageProviderToken] {
            let file = sourceURL(url)
            return (index.documents[.init(file.absoluteString)]?.occurrences ?? []).map {
                .init(range: $0.range, classification: "variable", modifiers: $0.role == .declaration ? ["declaration"] : [])
            }
        }

        private func sourceURL(_ url: URL) -> URL {
            if sources[url] != nil { return url }
            // Resolve aliases from this snapshot, never from the current file
            // system. Old analyses remain coherent after a symlink changes.
            return aliases[url.standardizedFileURL] ?? url
        }

        public func definition(in url: URL, at offset: Int) -> Target? {
            let url = sourceURL(url)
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
            let url = sourceURL(url)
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
            let uri = ToolingDocumentURI(url.absoluteString)
            for item in index.documents[uri]?.occurrences ?? [] where item.role == .declaration {
                guard item.symbol.hasPrefix("latex.citation:"), item.range.lowerBound <= offset,
                      offset < item.range.upperBound else { continue }
                let name = String(item.symbol.dropFirst("latex.citation:".count))
                if let targets = citations[name], targets.count == 1 {
                    return .init(name: name, citation: true, occurrence: targets[0], declaration: targets[0])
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
            let symbol = LaTeXProjectSession.symbol(binding.name, citation: binding.citation)
            var result: [Target] = []
            for (uri, occurrences) in index.occurrences(of: symbol) {
                guard let file = URL(string: uri.rawValue), let source = sources[file] else { continue }
                for occurrence in occurrences where occurrence.role == .reference {
                    result.append(.init(url: file, range: occurrence.range.lowerBound..<occurrence.range.upperBound, source: source))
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
                let uses = index.occurrences(of: LaTeXProjectSession.symbol(newName, citation: binding.citation))
                guard !uses.values.contains(where: { $0.contains { $0.role == .reference } }) else {
                    throw ToolingRenameError("The new key would capture an unresolved reference")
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

}
