# Native LL parser-state reuse

The LaTeX grammar candidate now uses `LLParseSession`, a shared facility inside
LL-Parsing. On a cache hit the predictive parser consumes a completed rule and
its CST without repeating that rule's predictions or reductions. The language
kit owns only session orchestration and language constraints.

## Safety and evidence

Only accepted syntactic parses seed subsequent revisions. The proof compares
terminal categories, exact source bytes and preceding trivia in unchanged token
prefixes/suffixes, including each completion's lookahead token. Differently
encoded but canonically equal Unicode strings are not interchangeable source.
Parser instance and boundary-policy changes invalidate the session.

Unmatched configured openers or discarded closers disable reuse for that update.
Recovered/rejected syntax does not seed the next cache. Independent clean rules
can otherwise be reused before recovery elsewhere; no repairs or diagnostics
are replayed. Environment-name validation always runs on the resulting CST,
even when the entire syntactic document was reused.

CST leaves are relocated in UTF-16 coordinates. The work is iterative, including
right-recursive lists. Carried nested completions expire after eight revisions
to bound source-buffer retention; closing a document should reset its session.
This does not provide persistent node identity or eliminate full CST traversal.

The shared experiment bundle reports lexer reuse as `tokens` and completed-rule
reuse as `parserStates`. Reused-rule counts include descendant completions whose
prediction/reduction work was skipped; rebuilt-rule counts are actual reductions.
Reused-token spans do not overlap. Neither count is inferred from an output diff.

## Measurement policy

The existing 18 scenarios remain. Four new 64/256 KiB histories change valid
formatting content near 10% and 90% of the document, exercising reuse without
forcing boundary recovery. Each history is compared against a stateless LL parse
with an independent lexer and against the existing reference-parser history.

`freshUpdate` includes full tokenization and stateless parsing; `update` includes
incremental tokenization, native session bookkeeping, parsing/materialization and
language validation. Engine construction, edit inference and output comparisons
are outside these intervals. Their ratio measures the combined update path,
not an isolated parser speedup. The fixed execution order is recorded in metadata.

Exact restoration after repairs is evaluated on interrupted cases only. A valid
content edit intentionally differs from the initial source without needing a
repair. Historical observation files remain unchanged.

## Reproduce and release

The shared additive API is published as **LL-Parsing 0.5.4**, commit `cb877e0`.
Candidate validation used a temporary local dependency override, restored after
each command. The normal LaTeX dependency now requires the public 0.5.4 release;
no sibling checkout is committed as a package dependency.

```sh
swift test
swift run -c release latex-grammar-experiment /tmp/latex-native-reuse-v5
```

The production LaTeX parser and ModEdit's provider selection remain unchanged.
Recovery-state replay, source-buffer slicing, persistent syntax nodes and an
agreed latency budget remain separate adoption work.

## Measured result

The release campaign exported 132 validated runs and passed 1,452
engine-versus-fresh comparisons (22 histories, three snapshots, two engines,
nine measured iterations after two warmups). All existing 18 scenarios preserve
status, repair cost/spelling, exact restoration and TAIL retention. The 18
interrupted candidate snapshots still give 14 exact restorations and 18 retained
TAIL leaves; the four new valid-edit histories are excluded from those totals.

| Valid edit | Reused rules | Rebuilt rules | Combined update | Fresh update |
|---|---:|---:|---:|---:|
| 64 KiB, 10% | 662 | 35 | 4.18 ms | 49.38 ms |
| 64 KiB, 90% | 444 | 253 | 12.82 ms | 49.25 ms |
| 256 KiB, 10% | 2,620 | 117 | 14.87 ms | 189.71 ms |
| 256 KiB, 90% | 1,750 | 987 | 46.48 ms | 188.07 ms |

These are local medians, not a latency guarantee. In particular, 46 ms is still
above a 16 ms interaction budget. Full token snapshots, boundary indexing,
right-recursive ancestor rebuilding and CST relocation remain measurable costs.
The comparison includes lexer reuse; it must not be presented as a standalone
LL parser speedup.

Validation: 68 shared LL tests, 43 LaTeX package tests, and the release campaign.
Compact evidence is [ParserReuseObservations.json](ParserReuseObservations.json).
The shared bundle also carries explicit parser-state reuse measurements and
fresh-update timings. Normal public dependencies are restored after candidate testing. LL-Parsing
0.5.4 is published and the LaTeX manifest requires that release.

The final standalone verification resolved public LL-Parsing 0.5.4 at
`cb877e01ab05aa94679d38b71dff90a3ccf86f19` and passed all 43 LaTeX tests without
a local override. LaTeX changes remain uncommitted for review.
