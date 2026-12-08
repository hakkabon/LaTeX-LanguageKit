import IncrementalParsing

/// Consumer-neutral projection of parser recovery. ModEdit and the language
/// server use the same IDs, diagnostics and literal insertion text.
public struct LaTeXRecoveryTooling: Sendable {
    public let diagnostics: [LanguageProviderDiagnostic]
    public let recoveryEdits: [LanguageProviderRecoveryEdit]

    public init(_ syntax: LaTeXSyntax) {
        var issues: [LanguageProviderDiagnostic] = []
        var edits: [LanguageProviderRecoveryEdit] = []
        for event in syntax.recovery.events {
            guard case .insert(let delimiter, let offset) = event.action else { continue }
            let text = delimiter.rawValue
            issues.append(.init(id: event.id, severity: .warning, message: "Missing \(text)",
                range: .init(location: offset, length: 0), expected: [text]))
            edits.append(.init(action: .insert(terminal: text, atUTF16Offset: offset),
                expected: [text], cost: event.cost, diagnosticID: event.id))
        }
        diagnostics = issues
        recoveryEdits = edits
    }

    /// The parser emits literal closing delimiters, never lexical categories.
    public static func recoveryReplacement(for action: LanguageProviderRecoveryAction) -> String? {
        guard case .insert(let text, _) = action else { return nil }
        return text
    }
}
