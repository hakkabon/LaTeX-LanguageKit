import Foundation
import Lexer
import Parser
import LaTeXLanguage
import LanguageExperimentProtocol

struct Experiment {
    let iterations: Int

    func run(scenarios: [Scenario]) throws -> (LanguageExperimentBundle, [Observation]) {
        var runs: [ParseExperimentRun] = []
        var observations: [Observation] = []
        let environment = ParserEngineMicrobenchmarkEnvironment.current
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif

        for scenario in scenarios {
            var times: [String: [UInt64]] = [:]
            // Replay the history for each sample. Grammar construction and
            // fresh-reference checks are outside the measured parse boundary.
            for iteration in 0..<(iterations + 2) {
                var ll = try GrammarEngine()
                var reference = try LaTeXParser()
                var old: String?
                for (step, sample) in scenario.samples.enumerated() {
                    let revision = UInt64(step + 1)
                    let change = old.map { edit(from: $0, to: sample.text, revision: revision - 1) }
                    let startLL = DispatchTime.now().uptimeNanoseconds
                    let output = ll.parse(sample.text, revision: revision, edit: change)
                    let llTime = DispatchTime.now().uptimeNanoseconds - startLL
                    let startReference = DispatchTime.now().uptimeNanoseconds
                    let syntax = reference.parse(sample.text, edit: change?.replacedRange,
                                                 replacementLength: change?.replacementLength ?? 0)
                    let referenceTime = DispatchTime.now().uptimeNanoseconds - startReference

                    var freshLL = try GrammarEngine(reusesParserState: false)
                    var freshReference = try LaTeXParser()
                    let freshStart = DispatchTime.now().uptimeNanoseconds
                    let freshOutput = freshLL.parse(sample.text, revision: revision, edit: nil)
                    let freshTime = DispatchTime.now().uptimeNanoseconds - freshStart
                    guard output.signature == freshOutput.signature,
                          signature(syntax) == signature(freshReference.parse(sample.text)) else {
                        throw ExperimentError.inequivalent("\(scenario.id) step \(step)")
                    }
                    if iteration >= 2 {
                        times["ll.\(step)", default: []].append(llTime)
                        times["fresh.\(step)", default: []].append(freshTime)
                        times["reference.\(step)", default: []].append(referenceTime)
                    }
                    if iteration == iterations + 1 {
                        let llRepairs = try repairs(output)
                        let referenceRepairs = try syntax.repairs.enumerated().map { index, repair in
                            guard case let .insert(spelling, at: offset) = repair else {
                                throw ExperimentError.inequivalent("Unsupported reference recovery")
                            }
                            return try ExperimentRecoveryEdit(sequence: index, kind: .insert, tokenKind: spelling,
                                range: .init(location: offset, length: 0), cost: 1)
                        }
                        var diagnostics = try output.result.diagnostics.enumerated().map { index, item in
                            let range = item.range.map { NSRange($0, in: sample.text) }
                                ?? NSRange(location: sample.text.utf16.count, length: 0)
                            return try ExperimentDiagnostic(id: "ll.\(index)", severity: .error, message: item.message,
                                range: .init(location: range.location, length: range.length),
                                expected: item.expected.map(\.description))
                        }
                        diagnostics += try output.lexicalDiagnostics.enumerated().map { index, item in
                            try ExperimentDiagnostic(id: "lexer.\(index)", severity: .error, message: item.message,
                                range: .init(location: item.range.lowerBound, length: item.range.count))
                        }
                        let refDiagnostics = try referenceRepairs.map {
                            try ExperimentDiagnostic(id: "reference.\($0.sequence)", severity: .warning,
                                message: "Missing \($0.tokenKind)", range: $0.range, expected: [$0.tokenKind])
                        }
                        let llTokens = try output.tokens.map {
                            try ExperimentToken(id: $0.id, kind: $0.kind, lexeme: $0.lexeme,
                                range: .init(location: $0.range.lowerBound, length: $0.range.count),
                                channel: $0.isEndOfInput ? .endOfFile : .source)
                        }
                        let llMedian = median(times["ll.\(step)"]!)
                        let referenceMedian = median(times["reference.\(step)"]!)
                        let llStatus = ExperimentParseStatus(rawValue: output.result.status.rawValue)!
                        let referenceStatus: ExperimentParseStatus = referenceRepairs.isEmpty ? .accepted : .recovered

                        runs.append(try makeRun(scenario: scenario.id, step: step, source: sample.text,
                            engine: "ll", grammar: ll.grammarText, tokens: llTokens, diagnostics: diagnostics,
                            recovery: llRepairs, status: llStatus, incremental: output.metrics.incremental || output.parserMetrics.reusedRules > 0,
                            reused: output.metrics.reusedPrefixTokenCount + output.metrics.reusedSuffixTokenCount,
                            rebuilt: output.metrics.generatedTokenCount, dimension: .tokens, time: llMedian,
                            parserMetrics: output.parserMetrics, freshTime: median(times["fresh.\(step)"]!)))
                        runs.append(try makeRun(scenario: scenario.id, step: step, source: sample.text,
                            engine: "reference", grammar: "LaTeXLanguage.LaTeXParser/reference-source-v6",
                            tokens: [], diagnostics: refDiagnostics, recovery: referenceRepairs,
                            status: referenceStatus, incremental: step > 0,
                            reused: reference.reusedNodeCount, rebuilt: syntax.nodes.count - reference.reusedNodeCount,
                            dimension: .syntaxNodes, time: referenceMedian))

                        for (engine, repairs, status, retained, duration) in [
                            ("ll", llRepairs, llStatus, output.retainsFollowingParagraph, llMedian),
                            ("reference", referenceRepairs, referenceStatus,
                             syntax.nodes.contains { $0.display.contains("TAIL") }, referenceMedian)
                        ] {
                            let inserted = repairs.filter { $0.kind == .insert }.map(\.tokenKind)
                            let exact = repairedSource(sample.text, edits: repairs).map {
                                $0.utf8.elementsEqual(scenario.samples[0].text.utf8)
                            } ?? false
                            observations.append(.init(scenario: scenario.id, step: step, engine: engine,
                                status: status.rawValue, shouldAccept: sample.shouldAccept,
                                insertions: inserted, expectedInsertions: sample.expectedInsertions,
                                repairIntentMatches: inserted == sample.expectedInsertions,
                                repairsRestoreInitialSource: exact, followingParagraphRetained: retained,
                                cost: repairs.reduce(0) { $0 + $1.cost }, medianNanoseconds: duration,
                                reusedRules: engine == "ll" ? output.parserMetrics.reusedRules : nil,
                                rebuiltRules: engine == "ll" ? output.parserMetrics.rebuiltRules : nil,
                                reusedParserTokens: engine == "ll" ? output.parserMetrics.reusedTokens : nil,
                                recoveryFallback: engine == "ll" ? output.parserMetrics.recoveryFallback : nil,
                                freshMedianNanoseconds: engine == "ll" ? median(times["fresh.\(step)"]!) : nil,
                                updateP95Nanoseconds: percentile95(times["\(engine).\(step)"]!),
                                repairedAccepted: engine == "ll" ? repairedAccepted(sample.text, repairs) : nil,
                                followingParagraphScopes: engine == "ll" ? output.followingParagraphScopes : nil,
                                expectedFollowingScopes: sample.expectedFollowingScopes))
                        }
                    }
                    old = sample.text
                }
            }
        }

        return (try .init(id: "latex-core-ll-adoption-v6", title: "LaTeX LL grammar recovery trial", runs: runs,
            metadata: [
                "buildConfiguration": configuration,
                "operatingSystem": environment.operatingSystem,
                "architecture": environment.architecture,
                "processorCount": String(environment.processorCount),
                "llRecoveryPolicy": "unmatched group/inline at BREAK, PARAGRAPH or EOF; display at PARAGRAPH or EOF; protect ancestor closers; discard unmatched closers",
                "llMinimumVersion": "0.5.4",
                "tailRetentionMetric": "TAIL in leaves; scope containment verified separately by focused tests",
                "reference": "Compiled LaTeXLanguage.LaTeXParser source",
                "referenceProvenance": "Source file hashes and git base revision are recorded by the adoption campaign; not a frozen 0.2.0 binary.",
                "referenceStatus": "Accepted means the reference API exported no insertion repairs.",
                "referenceTokenSnapshot": "Unavailable from the reference API; token array is empty.",
                "protectedTextPolicy": "Grammar lexical islands: verbatim/verbatim* to exact closer or EOF; URL to unescaped closing brace or line break. Token-boundary lexer restarts.",
                "candidateRuntime": "Incremental lexing and clean completed-rule memoization; unmatched boundaries force a normal recovery parse.",
                "candidateEnvironmentPolicy": "Complete literal CST environment pairs must match case-sensitively; closing-name replacements owned by LaTeXLanguage.",
                "boundary": "Lexer, token adaptation, parser update and environment validation; construction, edit inference, fresh checks and encoding excluded.",
                "parserReuse": "Accepted syntax only; exact token/gap and lookahead proof; UTF-16 range relocation; language constraints rerun.",
                "freshTiming": "Full lexer plus stateless LL parse; engine construction excluded; not an isolated parser speedup measurement.",
                "iterations": String(iterations), "warmups": "2",
                "executionOrder": "LL followed by reference",
                "quality": "Insertion spelling, byte restoration, repaired recognition, and explicit TAIL scope assertions are separate observations.",
                "p95": "Nearest-rank p95 of nine measured raw update durations per history step; not a window latency.",
                "cost": "Syntax inserts/deletes cost one; skips cost token count. One environment-name correction costs one, exported as delete(1)+insert(0). Rejected parses may export zero repairs."
            ]), observations)
    }
}
