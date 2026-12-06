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
        #expect(bundle.metadata["referenceCommit"] == "ead59d6")
        #expect(bundle.runs.filter { $0.execution.effective.id == "ll" }.allSatisfy {
            $0.reuse.measurements.allSatisfy { $0.dimension == .tokens }
        })
    }
}
