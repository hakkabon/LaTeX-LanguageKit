import Foundation
import Testing
import LanguageExperimentProtocol
@testable import LaTeXGrammarExperiment

struct GrammarExperimentTests {
    @Test func validCoreSamplesHaveConflictFreeLLParses() throws {
        for scenario in try Scenario.corpus() {
            var engine = try GrammarEngine()
            let result = engine.parse(scenario.samples[0].text, revision: 1, edit: nil)
            #expect(result.result.status == .accepted, "\(scenario.id): \(result.result.diagnostics)")
            #expect(result.result.diagnostics.isEmpty)
        }
    }

    @Test func editCampaignRoundTripsTheSharedBundle() throws {
        let scenarios = try Scenario.corpus()
        let (bundle, rows) = try Experiment(iterations: 1).run(scenarios: scenarios)
        #expect(try LanguageExperimentBundle.decode(json: bundle.json()) == bundle)
        #expect(bundle.runs.count == scenarios.reduce(0) { $0 + $1.samples.count } * 2)
        #expect(rows.count == bundle.runs.count)
        #expect(bundle.metadata["reference"] == "Compiled LaTeXLanguage.LaTeXParser source")
        #expect(bundle.runs.filter { $0.execution.effective.id == "ll" }.allSatisfy {
            Set($0.reuse.measurements.map(\.dimension)) == Set([.tokens, .parserStates])
        })
    }
}

extension GrammarExperimentTests {
    @Test func localRepairsRestoreSourceBeforeTheFollowingParagraph() throws {
        let localCases: Set<String> = ["nested-group", "fraction", "inline-dollar", "inline-parenthesis", "unicode-crlf"]
        for scenario in try Scenario.corpus() where localCases.contains(scenario.id) {
            var engine = try GrammarEngine()
            let sample = scenario.samples[1].text
            let result = engine.parse(sample, revision: 1, edit: nil)
            let edits = try repairs(result)
            #expect(result.result.status == .recovered, "\(scenario.id)")
            #expect(edits.filter { $0.kind == .insert }.map(\.tokenKind) == scenario.samples[1].expectedInsertions)
            #expect(repairedSource(sample, edits: edits) == scenario.samples[0].text)
            #expect(result.retainsFollowingParagraph)
            #expect(!tailIsInsideAnUnfinishedScope(result))
            #expect(edits.allSatisfy { $0.range.location < (sample as NSString).range(of: "TAIL").location })
        }
    }
    @Test func multilineGroupsAndInlineMathRemainValid() throws {
        for source in ["\\textbf{first\nsecond}\nTAIL", "$first\nsecond$\nTAIL", "\\(first\nsecond\\)\nTAIL",
                       "\\textbf{a {b\nc} d}\nTAIL"] {
            var engine = try GrammarEngine()
            let result = engine.parse(source, revision: 1, edit: nil)
            #expect(result.result.status == .accepted)
            #expect(result.result.recoveryEdits.isEmpty)
            #expect(result.retainsFollowingParagraph)
        }
    }
    @Test func strayCloserPreservesTheFollowingParagraphAndDeletingItRestoresSource() throws {
        let sample = "Text }\nTAIL"
        var engine = try GrammarEngine()
        let result = engine.parse(sample, revision: 1, edit: nil)
        let edits = try repairs(result)
        #expect(result.result.status == .recovered)
        #expect(result.retainsFollowingParagraph)
        #expect(edits.count == 1 && edits.first?.kind == .delete)
        #expect(repairedSource(sample, edits: edits) == "Text \nTAIL")
    }
    @Test func displayMathFinishesAtEOFRatherThanRejectingWithoutRepairs() throws {
        for source in ["$$first\nsecond\nTAIL", "\\[first\nsecond\nTAIL"] {
            var engine = try GrammarEngine()
            let result = engine.parse(source, revision: 1, edit: nil)
            #expect(result.result.status == .recovered)
            #expect(result.retainsFollowingParagraph)
            let edits = try repairs(result)
            #expect(edits.count == 1)
            #expect(edits.first?.range.location == source.utf16.count)
        }
    }
}

extension GrammarExperimentTests {
    @Test func nestedScopesPreserveValidChildrenAndEnclosingClosers() throws {
        for (broken, repaired) in [
            ("\\textbf{$x}\nTAIL", "\\textbf{$x$}\nTAIL"),
            ("$x{a$\nTAIL", "$x{a}$\nTAIL"),
            ("\\textbf{a \\emph{b\nc}\nTAIL", "\\textbf{a \\emph{b\nc}}\nTAIL"),
            ("$a{b\nTAIL", "$a{b}$\nTAIL"),
        ] {
            var engine = try GrammarEngine()
            let result = engine.parse(broken, revision: 1, edit: nil)
            #expect(result.result.status == .recovered)
            #expect(repairedSource(broken, edits: try repairs(result)) == repaired)
            #expect(!tailIsInsideAnUnfinishedScope(result))
        }
    }
}

/// Retaining the TAIL leaf alone is insufficient: it must also escape the
/// recovered inline/group scope so later text is not styled as its child.
private func tailIsInsideAnUnfinishedScope(_ output: GrammarEngine.Output) -> Bool {
    guard let tree = output.result.tree else { return true }
    var pending = [(tree, [String]())]
    while let (item, ancestors) = pending.popLast() {
        switch item {
        case .node(let name, let children):
            pending.append(contentsOf: children.map { ($0, ancestors + [name.name]) })
        case .leaf(let range):
            if output.source[range].contains("TAIL"), ancestors.contains(where: {
                ["group", "inlineDollar", "inlineParen"].contains($0)
            }) { return true }
        case .empty: break
        }
    }
    return false
}
