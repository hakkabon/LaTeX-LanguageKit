import Foundation
import LanguageExperimentProtocol

@main
struct Runner {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("LaTeX grammar experiment failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp/latex-grammar-experiment")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let (bundle, rows) = try Experiment(iterations: 9).run(scenarios: Scenario.corpus(includeScaling: true))
        try bundle.json().write(to: output.appendingPathComponent("experiment.json"), options: .atomic)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(rows).write(to: output.appendingPathComponent("observations.json"), options: .atomic)
        print("Wrote \(bundle.runs.count) verified runs to \(output.path)")
    }
}
