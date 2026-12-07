import Foundation
import IncrementalParsing
import Parser

/// A literal-name constraint found in the grammar CST. Ranges are UTF-16 source
/// coordinates; correction changes only the closing name, preserving its braces.
public struct LaTeXEnvironmentNameMismatch: Equatable, Sendable {
    public let openingName: String
    public let closingName: String
    public let openingNameRange: SourceRange
    public let closingNameRange: SourceRange
    public let closingCommandRange: SourceRange

    public var diagnostic: LanguageProviderDiagnostic {
        .init(id: "latex.environment.name.\(closingNameRange.location)", severity: .error,
              message: "Mismatched environment: expected \\end{\(openingName)}, found \\end{\(closingName)}",
              range: closingNameRange, expected: ["\\end{\(openingName)}"])
    }
    public var recoveryEdit: LanguageProviderRecoveryEdit {
        .init(action: .replace(terminal: closingName, range: closingNameRange, with: openingName),
              expected: [openingName], cost: 1, diagnosticID: diagnostic.id)
    }
}

/// Language-owned validation over the compact LaTeX grammar's `environment`
/// and `name` productions. Grammar/LL remain responsible for syntax. This pass
/// neither tokenizes source nor maintains a competing environment parser.
public struct LaTeXEnvironmentValidator: Sendable {
    public init() {}

    /// Compare complete, literal names in actual CST pairs. Synthetic/missing
    /// leaves, macro-computed names and names containing whitespace are left to
    /// syntax recovery or a future TeX expansion layer. Names are case-sensitive;
    /// custom names are allowed without a predefined environment catalogue.
    public func validate(_ tree: ParseTree?, source: String) -> [LaTeXEnvironmentNameMismatch] {
        var pending = tree.map { [$0] } ?? []
        var mismatches: [LaTeXEnvironmentNameMismatch] = []
        while let node = pending.popLast() {
            guard case .node(let rule, let children) = node else { continue }
            pending.append(contentsOf: children.reversed())
            guard rule.name == "environment", children.count == 5,
                  case .leaf(let begin) = children[0], source[begin] == "\\begin",
                  case .leaf(let end) = children[3], source[end] == "\\end",
                  let opening = name(children[1], source: source),
                  let closing = name(children[4], source: source), opening.value != closing.value else { continue }
            let command = NSRange(end.lowerBound..<closing.end, in: source)
            mismatches.append(.init(openingName: opening.value, closingName: closing.value,
                openingNameRange: opening.range, closingNameRange: closing.range,
                closingCommandRange: .init(location: command.location, length: command.length)))
        }
        // Preorder visits an outer pair before inner pairs, but its closer is
        // later. Source ordering keeps diagnostics and replay stable across edits.
        return mismatches.sorted { $0.closingNameRange.location < $1.closingNameRange.location }
    }

    private func name(_ node: ParseTree, source: String)
        -> (value: String, range: SourceRange, end: String.Index)? {
        guard case .node(let rule, let children) = node, rule.name == "name", children.count == 3,
              case .leaf(let open) = children[0], source[open] == "{",
              case .leaf(let valueRange) = children[1], !valueRange.isEmpty,
              case .leaf(let close) = children[2], source[close] == "}" else { return nil }
        let value = String(source[valueRange])
        guard !value.contains(where: { $0.isWhitespace || "\\{}$%".contains($0) }) else { return nil }
        let range = NSRange(valueRange, in: source)
        return (value, .init(location: range.location, length: range.length), close.upperBound)
    }
}
