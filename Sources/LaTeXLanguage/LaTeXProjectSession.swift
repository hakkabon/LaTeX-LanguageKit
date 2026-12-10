import Foundation
import BibTeXLanguage
import IncrementalParsing
import LanguageTooling

/// One committed include/bibliography closure. The host owns file loading and
/// change notifications; the kit owns literal names, graph edges and bindings.
public actor LaTeXProjectSession {
    struct Command: Sendable {
        let name: String
        let value: String
        let range: Range<Int>
    }
    static let citationCommands: Set<String> = ["\\cite", "\\citep", "\\citet", "\\autocite", "\\textcite", "\\parencite", "\\nocite"]
    static let bibliographyCommands: Set<String> = ["\\bibliography", "\\addbibresource"]
    struct Facts: Sendable { let commands: [Command]; let syntaxComplete: Bool }
    struct State: Sendable {
        var root: URL?
        var analysis: Analysis?
        var facts: [URL: Facts] = [:]
        var bibliographies: [URL: BibTeXAnalysis] = [:]
        var overlays: Set<URL> = []
    }
    private var state = State()
    public var latestAnalysis: Analysis? { state.analysis }
    public init() {}

    /// nil rechecks every closed file. A set promises a complete disk-change
    /// batch since the last successful call; an empty set is an overlay-only
    /// update. Newly discovered edges and closing overlays still load from disk.
    /// Failures/cancellation publish neither partial facts nor a partial index.
    public func analyze(root: URL, source: String, overlays: [URL: String],
                        changedFiles: Set<URL>? = nil,
                        load: @Sendable (URL) throws -> String?) throws -> Analysis {
        let update = LaTeXProjectUpdate(previous: state, root: root, source: source,
                                        overlays: overlays, changedFiles: changedFiles)
        let next = try update.run(load: load)
        try Task.checkCancellation()
        state = next
        return next.analysis!
    }

    static func symbol(_ name: String, citation: Bool) -> String {
        (citation ? "latex.citation:" : "latex.label:") + name
    }
    public enum ProjectError: Error { case sourceLimitExceeded, conflictingFileKinds(URL) }

    /// Work sets describe actual operations, not a claim of sublinear closure
    /// traversal. Sources and graph reachability are still checked each update.
    public struct UpdateMetrics: Sendable {
        public let loadedFiles: Set<URL>
        public let reparsedDocuments: Set<URL>
        public let reindexedDocuments: Set<URL>
        public let reboundDocuments: Set<URL>
        public let removedDocuments: Set<URL>
        public let dependencyAffectedDocuments: Set<URL>
    }
}
