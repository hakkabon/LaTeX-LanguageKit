import Foundation
import Grammar
import LanguageExperimentProtocol
import LaTeXLanguage
import LL_Parsing

struct Observation: Codable {
    let scenario: String
    let step: Int
    let engine: String
    let status: String
    let shouldAccept: Bool
    let insertions: [String]
    let expectedInsertions: [String]
    let repairIntentMatches: Bool
    let repairsRestoreInitialSource: Bool
    let followingParagraphRetained: Bool
    let cost: Int
    let medianNanoseconds: UInt64
    var reusedRules: Int? = nil
    var rebuiltRules: Int? = nil
    var reusedParserTokens: Int? = nil
    var recoveryFallback: Bool? = nil
    var freshMedianNanoseconds: UInt64? = nil
}

func signature(_ syntax: LaTeXSyntax) -> [String] {
    syntax.nodes.map { "\($0.kind)|\($0.range)|\($0.display)" }
        + syntax.repairs.map { String(describing: $0) }
}

func median(_ values: [UInt64]) -> UInt64 {
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

private func spelling(_ terminal: Terminal) -> String {
    guard case .string(let name) = terminal else { return terminal.description }
    return ["VERBATIM_END": "\\end{verbatim}", "VERBATIM_STAR_END": "\\end{verbatim*}",
            "URL_CLOSE": "}", "OPEN": "{", "CLOSE": "}", "MATH": "$", "DISPLAY": "$$",
            "PAREN_CLOSE": "\\)", "BRACKET_CLOSE": "\\]", "END": "\\end",
            "PAREN_OPEN": "\\(", "BRACKET_OPEN": "\\["][name] ?? name
}

func repairs(_ output: GrammarEngine.Output) throws -> [ExperimentRecoveryEdit] {
    var edits: [ExperimentRecoveryEdit] = try output.result.recoveryEdits.enumerated().map { index, repair in
        let kind: ExperimentRecoveryKind
        let name: String
        let position: Int
        let count: Int
        switch repair {
        case .insert(let terminal, let at):
            kind = .insert
            name = spelling(terminal)
            position = at
            count = 0
        case .delete(let terminal, let at):
            kind = .delete
            name = spelling(terminal)
            position = at
            count = 1
        case .skip(let terminals, let at):
            kind = .skip
            name = terminals.map(spelling).joined(separator: " ")
            position = at
            count = terminals.count
        }
        let start = output.tokens[min(position, output.tokens.count - 1)].range.lowerBound
        let end = count == 0 ? start
            : output.tokens[min(position + count - 1, output.tokens.count - 1)].range.upperBound
        return try .init(sequence: index, kind: kind, tokenKind: name,
                         range: .init(location: start, length: end - start), cost: max(1, count))
    }
    for (ordinal, mismatch) in output.environmentMismatches.enumerated() {
        // The shared experiment schema has insert/delete/skip, not replace.
        // Encode one semantic name correction as a whole-tag delete followed
        // by insertion at its end. Cost remains one (1 + 0), and both actions
        // link to the same diagnostic. The provider repair itself is name-only.
        let id = "ll.\(output.result.diagnostics.count - output.environmentMismatches.count + ordinal)"
        let range = mismatch.closingCommandRange
        edits.append(try .init(sequence: edits.count, kind: .delete,
            tokenKind: "\\end{\(mismatch.closingName)}",
            range: .init(location: range.location, length: range.length), cost: 1, diagnosticIDs: [id]))
        edits.append(try .init(sequence: edits.count, kind: .insert,
            tokenKind: "\\end{\(mismatch.openingName)}",
            range: .init(location: range.upperBound, length: 0), cost: 0, diagnosticIDs: [id]))
    }
    return edits
}

/// Apply original-coordinate repairs, preserving insertion order at a shared
/// offset. Unknown categories cannot be synthesized as user source text.
func repairedSource(_ source: String, edits: [ExperimentRecoveryEdit]) -> String? {
    let insertable: Set<String> = ["{", "}", "$", "$$", "\\(", "\\)", "\\[", "\\]", "\\end"]
    let ordered = edits.sorted { ($0.range.location, $0.sequence) < ($1.range.location, $1.sequence) }
    let text = source as NSString
    var cursor = 0
    var output = ""
    for edit in ordered {
        guard edit.range.location >= cursor, edit.range.end <= text.length else { return nil }
        output += text.substring(with: NSRange(location: cursor, length: edit.range.location - cursor))
        if edit.kind == .insert {
            guard insertable.contains(edit.tokenKind) || edit.tokenKind.hasPrefix("\\end{") else { return nil }
            output += edit.tokenKind
        }
        cursor = edit.range.end
    }
    output += text.substring(from: cursor)
    return output
}

func makeRun(scenario: String, step: Int, source: String, engine: String, grammar: String,
             tokens: [ExperimentToken], diagnostics: [ExperimentDiagnostic],
             recovery: [ExperimentRecoveryEdit], status: ExperimentParseStatus,
             incremental: Bool, reused: Int, rebuilt: Int, dimension: ReuseDimension,
             time: UInt64, parserMetrics: LLParserReuseMetrics? = nil,
             freshTime: UInt64? = nil) throws -> ParseExperimentRun {
    let document = try DocumentRevision(uri: "experiment://latex/\(scenario)", languageID: "latex",
        revision: UInt64(step + 1), coordinateSpace: .utf16, sourceLength: source.utf16.count,
        sourceFingerprint: StableFingerprint.fnv1a64(source))
    let artifact = try GrammarArtifactIdentity.sourceArtifact(id: "latex.\(engine)", languageID: "latex",
        revision: 1, notation: engine == "ll" ? "BNF with lexical specification" : "implementation identity",
        source: grammar)
    let identity = try ExperimentEngineIdentity(id: engine,
        displayName: engine == "ll" ? "LL grammar" : "Reference delimiters",
        algorithm: engine == "ll" ? "LL(1)" : "delimiter stack",
        implementation: engine == "ll" ? "LL-Parsing 0.5.4 + native clean-rule reuse + LaTeX validation" : "LaTeX-LanguageKit 0.2.0")
    var evidence: [ReuseMeasurement] = [try .init(dimension: dimension, reused: reused, rebuilt: rebuilt,
        strategy: engine == "ll" ? "restart-and-converge" : "line-checkpoints")]
    if let parserMetrics {
        evidence.append(try .init(dimension: .parserStates, reused: parserMetrics.reusedRules,
            rebuilt: parserMetrics.rebuiltRules, strategy: "clean-completed-rule-memoization"))
    }
    var timings = [try ExperimentMeasurement(name: "update", value: time, unit: "nanoseconds")]
    if let freshTime { timings.append(try .init(name: "freshUpdate", value: freshTime, unit: "nanoseconds")) }
    return try .init(id: "\(scenario).\(step).\(engine)", source: .init(document: document, text: source),
        grammar: artifact, tokenSnapshot: .init(document: document, grammar: artifact, tokens: tokens),
        execution: .init(requested: identity, effective: identity), disposition: .completed, status: status,
        diagnostics: diagnostics, recovery: .init(edits: recovery),
        reuse: .init(incremental: incremental, baseRevision: incremental ? UInt64(step) : nil,
            measurements: evidence), measurements: timings)
}
