import Foundation
import IncrementalParsing

/// Single-document bindings for literal label keys. The parser resumes only
/// outside open constructs, so completed occurrences before its restart point
/// retain both their meaning and their UTF-16 offsets.
public struct LaTeXLabelIndex: Sendable {
    private struct Occurrence: Sendable {
        let name: String
        let command: Range<Int>
        let key: Range<Int>
        let declaration: Bool
    }

    private var occurrences: [Occurrence] = []
    private var definitions: [String: [Range<Int>]] = [:]

    public init() {}

    public mutating func update(_ syntax: LaTeXSyntax, source: String, parser: LaTeXParser) {
        let nodes = syntax.nodes
        var start = parser.reusedNodeCount
        // TeX allows whitespace between a control word and its argument.
        // A checkpoint at that newline is safe for parsing but the preceding
        // command must see the edited group when we rebuild its binding.
        var previous = start
        while previous > 0, case .text = nodes[previous - 1].kind,
              nodes[previous - 1].display.allSatisfy({ $0.isWhitespace }) {
            previous -= 1
        }
        if previous > 0, case .text = nodes[previous - 1].kind,
           [#"\label"#, #"\ref"#].contains(nodes[previous - 1].display) {
            start = previous - 1
        }
        let restart = start < nodes.count ? nodes[start].range.lowerBound : parser.lastParsedRange.lowerBound
        while let last = occurrences.last, last.command.upperBound > restart {
            if last.declaration {
                definitions[last.name]?.removeLast()
                if definitions[last.name]?.isEmpty == true { definitions[last.name] = nil }
            }
            occurrences.removeLast()
        }

        let text = source as NSString
        var literalEnvironment: String?
        for i in start..<nodes.count {
            let node = nodes[i]
            switch node.kind {
            case .open(let name) where name == "env:verbatim" || name == "env:verbatim*":
                literalEnvironment = name
            case .close(let name) where name == literalEnvironment:
                literalEnvironment = nil
            case .text where literalEnvironment == nil:
                guard node.display == #"\label"# || node.display == #"\ref"# else { continue }
                var open = i + 1
                while open < nodes.count, case .text = nodes[open].kind,
                      nodes[open].display.allSatisfy({ $0.isWhitespace }) { open += 1 }
                guard open < nodes.count, case .open("group") = nodes[open].kind else { continue }
                var end = open + 1
                while end < nodes.count, case .text = nodes[end].kind { end += 1 }
                // A recovery closer has zero width. Wait for a real closing
                // brace before reporting an unresolved name while typing.
                guard end < nodes.count, case .close("group") = nodes[end].kind,
                      !nodes[end].range.isEmpty else { continue }
                let key = nodes[open].range.upperBound..<nodes[end].range.lowerBound
                let name = text.substring(with: NSRange(key))
                guard !name.isEmpty, !name.contains(where: { $0.isWhitespace || "\\%#".contains($0) }) else { continue }
                let declaration = node.display == #"\label"#
                occurrences.append(.init(name: name, command: node.range.lowerBound..<nodes[end].range.upperBound,
                                         key: key, declaration: declaration))
                if declaration { definitions[name, default: []].append(key) }
            default: break
            }
        }
    }

    public func definition(at offset: Int) -> Range<Int>? {
        guard let occurrence = occurrences.first(where: { $0.command.contains(offset) }),
              let targets = definitions[occurrence.name], targets.count == 1 else { return nil }
        return targets[0]
    }

    public var diagnostics: [LanguageProviderDiagnostic] {
        occurrences.compactMap { item in
            let targets = definitions[item.name] ?? []
            let message: String
            if item.declaration && targets.first != item.key {
                message = "Duplicate label ‘\(item.name)’"
            } else if !item.declaration && targets.isEmpty {
                message = "Unresolved reference ‘\(item.name)’"
            } else if !item.declaration && targets.count > 1 {
                message = "Ambiguous reference ‘\(item.name)’"
            } else { return nil }
            return .init(id: "latex.binding.\(item.key.lowerBound)", severity: .warning, message: message,
                         range: .init(location: item.key.lowerBound, length: item.key.count))
        }
    }
}
