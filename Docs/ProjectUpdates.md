# Dependency-aware LaTeX project updates

Retain one `LaTeXProjectSession` per entry document. Its immutable `Analysis`
contains the loaded sources, direct dependency edges, diagnostics, indexed
navigation/rename queries and actual update work sets. The language kit owns
literal include, label and citation policy. Language-Tooling's existing
`PersistentSemanticIndex` supplies occurrence postings and reverse edges;
this increment requires no new shared-tooling API or parser implementation.

## Input contract

```swift
let analysis = try await project.analyze(
    root: entryURL, source: currentRootText, overlays: openBuffers,
    changedFiles: changedDiskURLs, load: loadFile)
```

The root text is supplied explicitly. Open buffers override disk. Use consistent
file URLs; literal include aliases and their resolved targets are retained in
the graph. Queries use the alias resolution captured by their analysis snapshot.

- Omit `changedFiles` (or pass nil) to recheck every closed dependency. This is
  the safe default for editors without a complete file-change feed.
- Pass a set only when it covers all disk changes since the last **successful**
  update, including creation, deletion and changes to previously missing files.
- An empty set denotes an overlay-only update. Overlay contents are still
  compared exactly, including UTF-8 spellings with different UTF-16 lengths.
- New dependency edges load their sources. Closing an overlay reloads disk even
  when its URL is absent from `changedFiles`.
- After an error/cancellation, retain pending changes or request a full rescan.
  The session's `latestAnalysis` remains the last successfully committed result.

The existing 100-file / 8-MiB decoded UTF-8 source bounds apply to the reachable
closure. Cycles and missing dependencies make rename incomplete. A file used as
both a TeX include and a bibliography in the same closure is rejected rather
than silently mixing incompatible index projections.

## Invalidation and indexing

Changed source files rebuild their own CST-derived command facts or BibTeX
analysis. Unchanged facts are retained. Index records are replaced only when
source, file role or dependency edges change; files leaving the closure are
removed, including their declarations, uses and reverse edges.

Labels and citation keys use separate symbol namespaces. Unresolved uses are
indexed too: creating a previously missing declaration finds its existing users.
Declaration location changes invalidate those users and duplicate declarations.
A prose edit or bibliography-title change with stable declaration locations does
not require rebinding unrelated files. Definition targets still receive the
current source text, even when their ranges remain unchanged.

References and rename capture checks use symbol postings. Completion, hover,
diagnostics, semantic tokens and navigation use the same committed project
snapshot. Previously returned analyses remain queryable after updates, failures
and symlink retargeting. Index lifetime is the project session; the shared
checkpoint/restore facility remains available for a separate persistence workflow.

## Measured work campaign

`ProjectIncrementalityTests.workCampaignKeepsUnrelatedFilesOutOfTheRebuild`
asserts these counts for a 62-file book (root, 60 chapters, one bibliography):

| Update | Disk reads | Parsed files | Replaced index records | Rechecked binding files | Reused facts |
| --- | ---: | ---: | ---: | ---: | ---: |
| Initial load | 61 | 62 | 62 | 62 | 0 |
| Unchanged, complete change feed | 0 | 0 | 0 | 0 | 62 |
| Chapter prose edit | 1 | 1 | 1 | 1 | 61 |
| Label change used in another chapter | 1 | 1 | 1 | 2 | 61 |
| Bibliography title edit | 1 | 1 | 1 | 1 | 61 |

The root text is supplied by the host, so its loading is outside `loadedFiles`.
These are work counts, not wall-clock latency promises. Closure traversal,
source comparison, collection copies and immutable snapshot construction still
have project-wide costs. A changed file receives a fresh project-fact parse;
this is independent of the editor's incremental syntax/preview parser.

The differential campaign compares incremental and fresh sources, edges,
diagnostics, completeness, completion keys, semantic ranges and binding queries
at every UTF-16 offset. It covers shifted declarations, previously unresolved
uses, duplicates, namespace collisions, missing-file creation/deletion, changed
include closures, overlay closing, cycles, recovery, Unicode/CRLF, role changes,
source limits, loader failures, cancellation and immutable aliases.

```sh
swift test --filter ProjectIncrementalityTests
swift test --filter ProjectUpdateTests
swift build -c release --product latex-language-server
python3 Scripts/lsp-smoke.py .build/release/latex-language-server
```

The multi-root server campaign additionally checks that an event in one book
leaves an unrelated book untouched, and that failed/cancelled batches cannot
lose their invalidations before a later, different event.
