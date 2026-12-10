import Foundation
import Lexer

struct Sample: Codable {
    let text: String
    let shouldAccept: Bool
    let expectedInsertions: [String]
    var expectedFollowingScopes: [String]? = nil
}

struct Scenario: Codable {
    let id: String
    let samples: [Sample]

    static func corpus(includeScaling: Bool = false) throws -> [Scenario] {
        let url = Bundle.module.url(forResource: "InterruptedEdits", withExtension: "json")!
        var cases = try JSONDecoder().decode([Scenario].self, from: Data(contentsOf: url))
        if includeScaling {
            let line = String(repeating: "prose ", count: 80) + "\n"
            for size in [64, 256] {
                let count = size * 1024 / line.utf8.count
                for percent in [10, 90] {
                    let prefix = String(repeating: line, count: count * percent / 100)
                    let suffix = "\nTAIL\n" + String(repeating: line, count: count - count * percent / 100)
                    let valid = prefix + "\\textbf{value}" + suffix
                    let broken = prefix + "\\textbf{value" + suffix
                    cases.append(.init(id: "scale-\(size)KiB-\(percent)percent", samples: [
                        .init(text: valid, shouldAccept: true, expectedInsertions: []),
                        .init(text: broken, shouldAccept: false, expectedInsertions: ["}"]),
                        .init(text: valid, shouldAccept: true, expectedInsertions: []),
                    ]))
                    let changed = prefix + "\\textbf{other}" + suffix
                    cases.append(.init(id: "reuse-\(size)KiB-\(percent)percent", samples: [
                        .init(text: valid, shouldAccept: true, expectedInsertions: []),
                        .init(text: changed, shouldAccept: true, expectedInsertions: []),
                        .init(text: valid, shouldAccept: true, expectedInsertions: []),
                    ]))
                }
            }
        }
        return cases
    }
}

/// Edit inference runs outside the measured update boundary. Character
/// boundaries avoid splitting UTF-16 surrogate pairs and composed characters.
/// Compare their bytes: Character equality alone folds distinct source spellings.
func edit(from old: String, to new: String, revision: UInt64) -> IncrementalLexerEdit {
    let before = Array(old)
    let after = Array(new)
    var prefix = 0
    while prefix < min(before.count, after.count), String(before[prefix]).utf8.elementsEqual(String(after[prefix]).utf8) { prefix += 1 }
    var suffix = 0
    while suffix < min(before.count, after.count) - prefix,
          String(before[before.count - suffix - 1]).utf8.elementsEqual(String(after[after.count - suffix - 1]).utf8) { suffix += 1 }
    let start = String(before.prefix(prefix)).utf16.count
    let oldEnd = old.utf16.count - String(before.suffix(suffix)).utf16.count
    let newEnd = new.utf16.count - String(after.suffix(suffix)).utf16.count
    return .init(baseRevision: revision, replacedRange: start..<oldEnd, replacementLength: newEnd - start)
}
