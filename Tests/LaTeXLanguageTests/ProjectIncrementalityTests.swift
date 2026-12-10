import Foundation
import Testing
import LanguageTooling
@testable import LaTeXLanguage

/// The loader is synchronous, as in editor/file-system hosts. Record actual
/// reads independently of the producer's work metrics.
private final class ProjectFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL: String]
    private var reads: [URL] = []
    private var failingURL: URL?
    var failure: URL? {
        get { lock.withLock { failingURL } }
        set { lock.withLock { failingURL = newValue } }
    }
    init(_ values: [URL: String] = [:]) { self.values = values }
    func set(_ url: URL, _ source: String?) { lock.withLock { values[url] = source } }
    func load(_ url: URL) throws -> String? {
        try lock.withLock {
            reads.append(url)
            if failingURL == url { throw CocoaError(.fileReadUnknown) }
            return values[url]
        }
    }
    func takeReads() -> [URL] { lock.withLock { defer { reads = [] }; return reads } }
}

struct ProjectIncrementalityTests {
    private let root = URL(fileURLWithPath: "/project/main.tex")
    private let a = URL(fileURLWithPath: "/project/a.tex")
    private let b = URL(fileURLWithPath: "/project/b.tex")
    private let other = URL(fileURLWithPath: "/project/other.tex")
    private let bib = URL(fileURLWithPath: "/project/refs.bib")

    /// Compare every public binding query, not just recognition or counts. This
    /// catches stale target source text, shifted UTF-16 ranges and ghost postings.
    private func equivalent(_ result: LaTeXProjectSession.Analysis, source: String,
                            overlays: [URL: String], files: ProjectFiles) async throws {
        let fresh = try await LaTeXProjectSession().analyze(root: root, source: source, overlays: overlays, load: files.load)
        #expect(result.sources == fresh.sources)
        #expect(result.dependencies == fresh.dependencies)
        #expect(result.diagnostics == fresh.diagnostics)
        #expect(result.isComplete == fresh.isComplete)
        for citation in [true, false] { #expect(result.completionKeys(citation: citation) == fresh.completionKeys(citation: citation)) }
        for (url, text) in result.sources {
            #expect(result.semanticTokens(in: url) == fresh.semanticTokens(in: url))
            for offset in 0...text.utf16.count {
                #expect(result.definition(in: url, at: offset) == fresh.definition(in: url, at: offset))
                #expect(result.hover(in: url, at: offset) == fresh.hover(in: url, at: offset))
                #expect(result.prepareRename(in: url, at: offset) == fresh.prepareRename(in: url, at: offset))
                for flag in [true, false] {
                    #expect(result.references(in: url, at: offset, includeDeclaration: flag)
                        == fresh.references(in: url, at: offset, includeDeclaration: flag))
                }
                if result.isComplete, result.prepareRename(in: url, at: offset) != nil {
                    #expect(try result.rename(in: url, at: offset, to: "trial") == fresh.rename(in: url, at: offset, to: "trial"))
                }
            }
        }
    }
    @Test func onlyChangedFactsAndConsumersOfChangedDeclarationsAreRebuilt() async throws {
        let source = "\\input{a}\\input{b}\\input{other}\\bibliography{refs}"
        let files = ProjectFiles([a: "\\label{k}\\label{book}", b: "\\ref{k}\\ref{future}\\cite{book}",
                                  other: "\\ref{book}", bib: "@book{book,title={Old}}"])
        let session = LaTeXProjectSession()
        _ = try await session.analyze(root: root, source: source, overlays: [:], load: files.load)
        _ = files.takeReads()
        files.set(a, "\\label{k}\\label{book} prose")
        let prose = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
        #expect(files.takeReads() == [a])
        #expect(prose.updateMetrics.reparsedDocuments == [a])
        #expect(prose.updateMetrics.reindexedDocuments == [a])
        #expect(prose.updateMetrics.reboundDocuments == [a])
        #expect(prose.updateMetrics.dependencyAffectedDocuments == [root])
        #expect(prose.definition(in: b, at: 5)?.source.hasSuffix("prose") == true)
        try await equivalent(prose, source: source, overlays: [:], files: files)

        files.set(a, "\\label{k}\\label{book}\\label{future}")
        let added = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
        #expect(added.updateMetrics.reboundDocuments == [a, b])
        #expect(added.diagnostics[b] == nil)
        try await equivalent(added, source: source, overlays: [:], files: files)

        files.set(bib, "@book{book,title={New}}")
        let title = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [bib], load: files.load)
        #expect(title.updateMetrics.reboundDocuments == [bib])
        #expect(title.definition(in: b, at: (title.sources[b]! as NSString).range(of: "book").location)?.source.contains("New") == true)
        try await equivalent(title, source: source, overlays: [:], files: files)

        files.set(bib, "😀\r\n@book{different,title={New}}")
        let renamed = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [bib], load: files.load)
        #expect(renamed.updateMetrics.reboundDocuments == [bib, b])
        #expect(renamed.diagnostics[b]?.contains { $0.message.contains("Unresolved citation") } == true)
        #expect(renamed.diagnostics[other] == nil) // Same spelling, separate label namespace.
        try await equivalent(renamed, source: source, overlays: [:], files: files)
    }
    @Test func missingFilesCreationDeletionAndNewEdgesRemainDependencies() async throws {
        let files = ProjectFiles(), session = LaTeXProjectSession()
        let source = "\\input{a}\\ref{k}"
        let missing = try await session.analyze(root: root, source: source, overlays: [:], load: files.load)
        #expect(missing.dependencies[root] == [a])
        #expect(missing.trackedFiles.contains(a))
        files.set(a, "\\label{k}")
        let created = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
        #expect(created.updateMetrics.reindexedDocuments == [a])
        #expect(created.updateMetrics.reboundDocuments == [a, root])
        #expect(created.diagnostics.isEmpty)
        try await equivalent(created, source: source, overlays: [:], files: files)
        files.set(a, nil)
        let deleted = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
        #expect(deleted.updateMetrics.removedDocuments == [a])
        #expect(deleted.completionKeys(citation: false).isEmpty)
        #expect(deleted.references(in: root, at: (source as NSString).range(of: "k").location).isEmpty)
        #expect(created.definition(in: root, at: (source as NSString).range(of: "k").location)?.source == "\\label{k}") // Immutable old snapshot.
        try await equivalent(deleted, source: source, overlays: [:], files: files)
        let detached = try await session.analyze(root: root, source: "plain", overlays: [:], changedFiles: [], load: files.load)
        #expect(!detached.trackedFiles.contains(a))
        files.set(a, "\\label{k}")
        let ignored = try await session.analyze(root: root, source: "plain", overlays: [:], changedFiles: [a], load: files.load)
        #expect(ignored.updateMetrics.loadedFiles.isEmpty)
        let reattached = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [], load: files.load)
        #expect(reattached.updateMetrics.loadedFiles == [a])
        try await equivalent(reattached, source: source, overlays: [:], files: files)
    }
    @Test func overlaysClosingBuffersCyclesAndConservativeRescansMatchFresh() async throws {
        let files = ProjectFiles([a: "\\label{disk}", b: "\\ref{buffer}"]), session = LaTeXProjectSession()
        let source = "\\input{a}\\input{b}\\ref{disk}"
        let opened = try await session.analyze(root: root, source: source, overlays: [a: "\\label{buffer}"], load: files.load)
        #expect(opened.updateMetrics.loadedFiles == [b])
        let closed = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [], load: files.load)
        #expect(closed.updateMetrics.loadedFiles == [a])
        try await equivalent(closed, source: source, overlays: [:], files: files)
        files.set(a, "é\r\n\\label{disk}\\input{main}")
        let cyclic = try await session.analyze(root: root, source: source, overlays: [:], load: files.load)
        #expect(!cyclic.isComplete)
        #expect(cyclic.diagnostics[a]?.contains { $0.message.contains("cycle") } == true)
        try await equivalent(cyclic, source: source, overlays: [:], files: files)
        for body in ["e\u{301}\r\n\\label{disk}", "\\label{disk}\\label{disk}", "\\textbf{unfinished\n\\ref{disk}", "\\label{disk}"] {
            files.set(a, body)
            let next = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
            try await equivalent(next, source: source, overlays: [:], files: files)
        }
        // No change hints means the host makes no watcher-completeness promise.
        files.set(a, "\\label{new}")
        let disk = try await session.analyze(root: root, source: source, overlays: [:], load: files.load)
        #expect(disk.updateMetrics.loadedFiles == [a, b])
        try await equivalent(disk, source: source, overlays: [:], files: files)
    }
    @Test func failedAndCancelledUpdatesKeepTheCommittedSnapshot() async throws {
        let files = ProjectFiles([a: "\\label{k}"]), session = LaTeXProjectSession()
        let source = "\\input{a}\\ref{k}"
        let initial = try await session.analyze(root: root, source: source, overlays: [:], load: files.load)
        files.failure = a
        await #expect(throws: (any Error).self) {
            try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
        }
        #expect(await session.latestAnalysis?.sources == initial.sources)
        files.failure = nil
        files.set(a, String(repeating: "x", count: 8 * 1024 * 1024 + 1))
        await #expect(throws: (any Error).self) {
            try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
        }
        #expect(await session.latestAnalysis?.sources == initial.sources)
        files.set(a, "\\label{new}")
        let cancelled = Task {
            try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a]) { url in
                withUnsafeCurrentTask { $0?.cancel() }
                return try files.load(url)
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(await session.latestAnalysis?.sources == initial.sources)
        let retry = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [a], load: files.load)
        try await equivalent(retry, source: source, overlays: [:], files: files)
    }
    @Test func changingAnUnchangedFilesRoleInvalidatesItsIndexProjection() async throws {
        let file = URL(fileURLWithPath: "/project/data.tex"), files = ProjectFiles()
        files.set(file, "@book{k,title={Entry}}")
        let session = LaTeXProjectSession()
        for source in ["\\bibliography{data.tex}\\cite{k}", "\\input{data.tex}\\cite{k}", "\\bibliography{data.tex}\\cite{k}"] {
            let result = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [], load: files.load)
            #expect(result.updateMetrics.reindexedDocuments == [root, file])
            try await equivalent(result, source: source, overlays: [:], files: files)
        }
    }
    @Test func snapshotQueriesKeepTheirCapturedAliasResolution() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = directory.appendingPathComponent("main.tex"), link = directory.appendingPathComponent("alias.tex")
        let a = directory.appendingPathComponent("a.tex"), b = directory.appendingPathComponent("b.tex")
        try "\\label{k}".write(to: a, atomically: true, encoding: .utf8)
        try "\\label{other}".write(to: b, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        let session = LaTeXProjectSession(), source = "\\input{alias}\\ref{k}"
        let first = try await session.analyze(root: entry, source: source, overlays: [:]) { try String(contentsOf: $0, encoding: .utf8) }
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: b)
        let second = try await session.analyze(root: entry, source: source, overlays: [:], changedFiles: [link]) { try String(contentsOf: $0, encoding: .utf8) }
        #expect(first.definition(in: link, at: 7)?.url == a)
        #expect(second.definition(in: link, at: 7)?.url == b)
        #expect(second.updateMetrics.dependencyAffectedDocuments.contains(entry))
    }
    @Test func workCampaignKeepsUnrelatedFilesOutOfTheRebuild() async throws {
        let children = (0..<60).map { URL(fileURLWithPath: "/project/d\($0).tex") }
        let source = children.map { "\\input{\($0.deletingPathExtension().lastPathComponent)}" }.joined()
            + "\\bibliography{refs}\\cite{book}"
        var bodies = Dictionary(uniqueKeysWithValues: children.enumerated().map { i, url in (url, "\\label{d\(i)}\\ref{d\((i + 1) % 60)}") })
        bodies[bib] = "@book{book,title={Old}}"
        let files = ProjectFiles(bodies), session = LaTeXProjectSession()
        let initial = try await session.analyze(root: root, source: source, overlays: [:], load: files.load)
        #expect(initial.sources.count == 62)
        #expect(initial.updateMetrics.reindexedDocuments.count == 62)
        let idle = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [], load: files.load)
        #expect(idle.updateMetrics.loadedFiles.isEmpty && idle.updateMetrics.reparsedDocuments.isEmpty)
        #expect(idle.updateMetrics.reindexedDocuments.isEmpty && idle.updateMetrics.reboundDocuments.isEmpty)
        #expect(idle.reusedDocuments == 62)
        files.set(children[0], bodies[children[0]]! + " prose")
        let prose = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [children[0]], load: files.load)
        #expect(prose.updateMetrics.loadedFiles.count == 1)
        #expect(prose.updateMetrics.reparsedDocuments.count == 1)
        #expect(prose.updateMetrics.reindexedDocuments.count == 1)
        #expect(prose.updateMetrics.reboundDocuments.count == 1)
        #expect(prose.reusedDocuments == 61)
        files.set(children[0], "\\label{renamed}\\ref{d1}")
        let binding = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [children[0]], load: files.load)
        #expect(binding.updateMetrics.reboundDocuments == [children[0], children[59]])
        #expect(binding.updateMetrics.reparsedDocuments.count == 1)
        files.set(bib, "@book{book,title={New}}")
        let title = try await session.analyze(root: root, source: source, overlays: [:], changedFiles: [bib], load: files.load)
        #expect(title.updateMetrics.reboundDocuments == [bib])
        #expect(title.updateMetrics.loadedFiles.count == 1)
        #expect(title.reusedDocuments == 61)
        print("PROJECT_WORK files=62 idle=0/0/0/0 prose=1/1/1/1 declaration=1/1/1/2 bibliography=1/1/1/1 (read/parse/index/bind)")
    }
}
