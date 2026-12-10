import Foundation
import IncrementalParsing
import LanguageTooling

/// Read-only editing queries over the production CST. Protected examples and
/// comments are excluded using node boundaries; the transport never scans TeX.
public struct LaTeXEditingFeatures: Sendable {
    private let source: String
    private let syntax: LaTeXSyntax
    private static let commands: [String: String] = [
        "\\section": "Section heading", "\\subsection": "Subsection heading",
        "\\textbf": "Bold text", "\\emph": "Emphasized text", "\\frac": "Math fraction",
        "\\begin": "Begin a named environment", "\\end": "End a named environment",
        "\\label": "Declare a cross-reference label", "\\ref": "Reference a label",
        "\\cite": "Cite bibliography keys", "\\citep": "Parenthetical citation",
        "\\citet": "Textual citation", "\\input": "Include a TeX source file",
        "\\include": "Include a chapter", "\\bibliography": "Load bibliography resources",
        "\\addbibresource": "Load a bibliography resource", "\\alpha": "Greek alpha: α",
        "\\beta": "Greek beta: β", "\\url": "Literal URL"]
    public init(source: String, syntax: LaTeXSyntax) { self.source = source; self.syntax = syntax }

    public func completions(at offset: Int, labels: [String], citations: [String]) -> [ToolingCompletionItem] {
        guard let index = eligibleNode(at: offset) else { return [] }
        let text = source as NSString, nodes = syntax.nodes, map = SourceLineMap(source)
        // Complete a control word including its backslash; client word rules
        // normally omit that character and would otherwise duplicate it.
        let node = nodes[index], raw = text.substring(with: NSRange(node.range))
        if raw.hasPrefix("\\"), !Self.isInlineVerbatim(raw), offset > node.range.lowerBound {
            let wordLength = 1 + raw.dropFirst().prefix(while: { $0.isLetter && $0.isASCII }).utf16.count
            let end = node.range.lowerBound + wordLength
            if offset <= end {
                let prefix = text.substring(with: NSRange(location: node.range.lowerBound, length: offset - node.range.lowerBound))
                return Self.commands.keys.sorted().filter { $0.hasPrefix(prefix) }.map {
                    .init(label: $0, kind: .keyword, detail: Self.commands[$0]!, insertText: $0,
                          replacementRange: map.toolingRange(.init(node.range.lowerBound, end)))
                }
            }
        }
        // Required literal argument of \ref or a citation. Complete only the
        // current comma-separated key, preserving other keys and punctuation.
        guard let open = nodes.indices.last(where: { i in
            i <= index && nodes[i].range.upperBound <= offset && { if case .open("group") = nodes[i].kind { return true }; return false }()
        }), open > 0 else { return [] }
        var command = open - 1
        while command > 0, nodes[command].display.allSatisfy(\.isWhitespace) { command -= 1 }
        let name = nodes[command].display
        let isCitation = ["\\cite", "\\citep", "\\citet", "\\autocite", "\\textcite", "\\parencite", "\\nocite"].contains(name)
        guard name == "\\ref" || isCitation else { return [] }
        var close = open + 1
        while close < nodes.count { if case .text = nodes[close].kind { close += 1 } else { break } }
        guard close < nodes.count, offset <= nodes[close].range.lowerBound else { return [] }
        let lower = nodes[open].range.upperBound, upper = nodes[close].range.lowerBound
        let body = text.substring(with: NSRange(location: lower, length: upper - lower))
        guard !body.contains(where: { "\\%{}\r\n".contains($0) }) else { return [] }
        var start = offset, end = offset
        while start > lower, text.character(at: start - 1) != 44 { start -= 1 }
        while start < offset, text.character(at: start) == 32 || text.character(at: start) == 9 { start += 1 }
        while end < upper, text.character(at: end) != 44 { end += 1 }
        while end > offset, text.character(at: end - 1) == 32 || text.character(at: end - 1) == 9 { end -= 1 }
        let prefix = text.substring(with: NSRange(location: start, length: offset - start))
        return (isCitation ? citations : labels).filter { $0.hasPrefix(prefix) }.map {
            .init(label: $0, kind: .constant, detail: isCitation ? "Bibliography key" : "LaTeX label", insertText: $0,
                  replacementRange: map.toolingRange(.init(start, end)))
        }
    }
    public func hover(at offset: Int) -> ToolingHover? {
        guard let index = eligibleNode(at: offset) else { return nil }
        let node = syntax.nodes[index], raw = (source as NSString).substring(with: NSRange(node.range))
        let name = "\\" + raw.dropFirst().prefix(while: { $0.isASCII && $0.isLetter })
        guard raw.hasPrefix("\\"), let description = Self.commands[name] else { return nil }
        return .init(contents: "\(name): \(description)", range: SourceLineMap(source).toolingRange(
            .init(node.range.lowerBound, node.range.lowerBound + name.utf16.count)))
    }
    /// Baseline lexical coloring uses source spelling, not substituted display
    /// text (\alpha may display as α). Synthetic recovery nodes have no token.
    public var semanticTokens: [LanguageProviderToken] {
        let text = source as NSString
        var protected = false
        return syntax.nodes.compactMap { node in
            guard !node.range.isEmpty else { return nil }
            let raw = text.substring(with: NSRange(node.range))
            if case .close(let name) = node.kind, name == "env:verbatim" || name == "env:verbatim*" { protected = false }
            var type: String?
            if protected || Self.isInlineVerbatim(raw) { type = "string" }
            else if raw.hasPrefix("%") { type = "comment" }
            else if raw.hasPrefix("\\") { type = "keyword" }
            else if case .open = node.kind { type = "operator" }
            else if case .close = node.kind { type = "operator" }
            if case .open(let name) = node.kind, name == "env:verbatim" || name == "env:verbatim*" { protected = true }
            return type.map { .init(range: .init(node.range.lowerBound, node.range.upperBound), classification: $0) }
        }
    }
    /// Match the CST token's control-word boundary, not a prefix such as
    /// \verbatimish. The lexer already determines the actual protected extent.
    private static func isInlineVerbatim(_ raw: String) -> Bool {
        guard raw.hasPrefix("\\verb") else { return false }
        let suffix = raw.dropFirst(5)
        guard let first = suffix.first else { return false }
        return !first.isWhitespace && !(first.isASCII && first.isLetter)
    }
    private func eligibleNode(at offset: Int) -> Int? {
        var protected = false, candidate: Int?
        let text = source as NSString
        for (i, node) in syntax.nodes.enumerated() {
            if case .close(let name) = node.kind, name == "env:verbatim" || name == "env:verbatim*" { protected = false }
            if node.range.lowerBound <= offset, offset <= node.range.upperBound, !node.range.isEmpty {
                let raw = text.substring(with: NSRange(node.range))
                // At a token boundary prefer the previous token for completion.
                if candidate == nil, !protected, !raw.hasPrefix("%"), !Self.isInlineVerbatim(raw) { candidate = i }
                if protected || raw.hasPrefix("%") || Self.isInlineVerbatim(raw) { return nil }
            }
            if case .open(let name) = node.kind, name == "env:verbatim" || name == "env:verbatim*" { protected = true }
        }
        return candidate
    }
}
