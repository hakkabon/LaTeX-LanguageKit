import Foundation
import Grammar
import Lexer
import LL_Parsing
import LaTeXLanguage
import Parser

/// The candidate uses the ecosystem grammar reader and lexer. Only the
/// category-to-Terminal adapter and candidate orchestration belong here;
/// environment-name constraints are owned by LaTeXLanguage.
struct GrammarEngine {
    let grammarText: String
    let parser: LLParser
    /// Language policy declares the boundaries; LL owns stack unwinding and
    /// repair construction. Pair indexing leaves valid multiline scopes alone.
    private let recoveryBoundaries: [LLRecoveryBoundary] = [
        // A URL body is a lexical island: percent signs, math delimiters and
        // commands inside it never reach ordinary LaTeX productions. Complete
        // URLs are atomic; URL_CLOSE is a synthetic-only recovery terminal
        // so ordinary group-closer indexing cannot steal their braces. A line
        // break ends an unfinished URL so recovery can preserve later prose.
        .init(scope: .init(name: "url"), opening: .string(string: "URL_BODY"), closing: .string(string: "URL_CLOSE"),
              synchronization: [.string(string: "BREAK"), .string(string: "PARAGRAPH"), .meta(.eof)]),
        .init(scope: .init(name: "group"), opening: .string(string: "OPEN"), closing: .string(string: "CLOSE"),
              synchronization: [.string(string: "BREAK"), .string(string: "PARAGRAPH"), .meta(.eof)], discardUnmatchedClosing: true),
        .init(scope: .init(name: "inlineDollar"), opening: .string(string: "MATH"), closing: .string(string: "MATH"),
              synchronization: [.string(string: "BREAK"), .string(string: "PARAGRAPH"), .meta(.eof)]),
        .init(scope: .init(name: "inlineParen"), opening: .string(string: "PAREN_OPEN"), closing: .string(string: "PAREN_CLOSE"),
              synchronization: [.string(string: "BREAK"), .string(string: "PARAGRAPH"), .meta(.eof)], discardUnmatchedClosing: true),
        .init(scope: .init(name: "displayDollar"), opening: .string(string: "DISPLAY"), closing: .string(string: "DISPLAY"),
              synchronization: [.string(string: "PARAGRAPH"), .meta(.eof)]),
        .init(scope: .init(name: "displayBracket"), opening: .string(string: "BRACKET_OPEN"), closing: .string(string: "BRACKET_CLOSE"),
              synchronization: [.string(string: "PARAGRAPH"), .meta(.eof)], discardUnmatchedClosing: true),
    ]
    private var parserSession = LLParseSession()
    private let reusesParserState: Bool
    var tokenizer: RestartAndConvergeTokenizer<GrammarDrivenLexer>

    init(reusesParserState: Bool = true) throws {
        self.reusesParserState = reusesParserState
        let url = Bundle.module.url(forResource: "LaTeXCore", withExtension: "grammar")!
        grammarText = try String(contentsOf: url, encoding: .utf8)
        let reader = GrammarParser(grammar: grammarText, reportsDiagnostics: false)
        let syntax = reader.parse()
        guard reader.diagnostics.isEmpty else {
            throw ExperimentError.invalidGrammar(reader.diagnostics.map(\.description).joined(separator: "\n"))
        }
        let lowered = StandardNotation().rewriteToStandardNotation(syntax: syntax)
        let grammar = Grammar(productions: lowered.0, start: NonTerminal(name: lowered.start),
                              lexicalTokens: lowered.lexical)
        parser = LLParser(grammar: grammar)
        // Protected tokens cross line breaks. Restart at the token opener,
        // including when an edit removes its closing environment marker.
        let scanner = try GrammarDrivenLexer(specification: reader.lexicalSpecification, restartPolicy: .tokenBoundary)
        tokenizer = RestartAndConvergeTokenizer(scanner: scanner)
    }

    mutating func parse(_ source: String, revision: UInt64, edit: IncrementalLexerEdit?) -> Output {
        let lexed = tokenizer.tokenize(revision: revision, text: source, edit: edit)
        let stream = Stream(source: source, tokens: lexed.output.tokens)
        let syntax = reusesParserState
            ? parserSession.parse(parser: parser, stream: stream, boundaries: recoveryBoundaries)
            : parser.parseWithRecovery(stream: stream, boundaries: recoveryBoundaries)
        let names = LaTeXEnvironmentValidator().validate(syntax.tree, source: source)
        let diagnostics = names.map { mismatch in
            let lower = String.Index(utf16Offset: mismatch.closingNameRange.location, in: source)
            let upper = String.Index(utf16Offset: mismatch.closingNameRange.upperBound, in: source)
            return ParseDiagnostic(reason: .unmatchedPattern, message: mismatch.diagnostic.message,
                range: lower..<upper, expected: [.string(string: mismatch.openingName)],
                found: .string(string: mismatch.closingName), source: source)
        }
        // LL recognizes structural syntax; the candidate accepts input only
        // after its language-owned name constraints have passed as well.
        let result = LLParseResult(status: syntax.status == .accepted && !names.isEmpty ? .recovered : syntax.status,
            tree: syntax.tree, diagnostics: syntax.diagnostics + diagnostics, recoveryEdits: syntax.recoveryEdits)
        return Output(source: source, tokens: lexed.output.tokens, result: result, environmentMismatches: names,
                      lexicalDiagnostics: lexed.output.diagnostics, lexicalElements: lexed.output.elements, metrics: lexed.metrics,
                      parserMetrics: reusesParserState ? parserSession.metrics : .init())
    }

    struct Output {
        let source: String
        let tokens: [GrammarLexicalToken]
        let result: LLParseResult
        /// Semantic replacements stay range-based rather than pretending to be
        /// LL terminal insertions. Experiment export projects them separately.
        let environmentMismatches: [LaTeXEnvironmentNameMismatch]
        let lexicalDiagnostics: [GrammarLexicalDiagnostic]
        let lexicalElements: [GrammarLexicalElement]
        let metrics: RestartAndConvergeMetrics
        let parserMetrics: LLParserReuseMetrics

        /// Iterate explicitly because the right-recursive items production
        /// makes deep trees in the scaled cases.
        private var treeFacts: (signature: [String], retainsTail: Bool) {
            guard let tree = result.tree else { return (["no-tree"], false) }
            var pending = [tree]
            var parts: [String] = []
            var retainsTail = false
            while let item = pending.popLast() {
                switch item {
                case .leaf(let range):
                    parts.append("leaf:\(NSRange(range, in: source))")
                    if source[range].contains("TAIL") { retainsTail = true }
                case .node(let name, let children):
                    parts.append("node:\(name.name):\(children.count)")
                    pending.append(contentsOf: children.reversed())
                case .empty:
                    parts.append("empty")
                }
            }
            return (parts, retainsTail)
        }

        /// Track only semantic scopes rather than copying every right-recursive
        /// ancestor path. A retained TAIL leaf can still be swallowed by math.
        var followingParagraphScopes: [String] {
            guard let tree = result.tree else { return [] }
            enum Event { case enter(ParseTree), leave }
            let scoped: Set<String> = ["group", "inlineDollar", "inlineParen", "displayDollar", "displayBracket", "environment", "verbatim", "verbatimStar", "url"]
            var pending: [Event] = [.enter(tree)]
            var active: [String] = []
            var found: Set<String> = []
            while let event = pending.popLast() {
                switch event {
                case .leave: active.removeLast()
                case .enter(.node(let name, let children)):
                    if scoped.contains(name.name) { active.append(name.name); pending.append(.leave) }
                    pending.append(contentsOf: children.reversed().map(Event.enter))
                case .enter(.leaf(let range)):
                    if source[range].contains("TAIL") { found.formUnion(active) }
                case .enter(.empty): break
                }
            }
            return found.sorted()
        }

        var retainsFollowingParagraph: Bool { treeFacts.retainsTail }

        var signature: [String] {
            var parts = tokens.map { "\($0.kind)|\($0.lexeme)|\($0.range)" }
            parts += lexicalDiagnostics.map { "\($0.message)|\($0.range)" }
            parts += result.diagnostics.map { "\($0.reason)|\($0.tokenIndex ?? -1)|\($0.expected)|\($0.message)|\($0.range.map { NSRange($0, in: source).description } ?? "nil")" }
            parts += result.recoveryEdits.map(\.description)
            parts += environmentMismatches.map { "environment:\($0.openingName):\($0.closingName):\($0.closingNameRange)" }
            parts.append(result.status.rawValue)
            parts += treeFacts.signature
            return parts
        }
    }
}

private struct Stream: TokenStream {
    let source: String
    let tokens: [GrammarLexicalToken]
    var count: Int { tokens.count }

    func terminal(at position: Int) -> (terminal: Terminal, range: Range<String.Index>) {
        let token = tokens[position]
        let lower = String.Index(utf16Offset: token.range.lowerBound, in: source)
        let upper = String.Index(utf16Offset: token.range.upperBound, in: source)
        return (token.isEndOfInput ? .meta(.eof) : Terminal(string: token.kind), lower..<upper)
    }
}

enum ExperimentError: Error {
    case invalidGrammar(String)
    case inequivalent(String)
}
