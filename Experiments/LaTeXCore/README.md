# LaTeX grammar recovery experiment

> Historical campaign. See the [current adoption decision](AdoptionDecision.md).
> Older metadata labels the reference as 0.2.0/`ead59d6`, but the executable
> compiles the checkout’s reference source; source hashes identify the measured
> implementation. The new adoption runner records that distinction explicitly.
> Use the original checkout to reproduce these archived counts and timings;
> the current corpus and adoption runner include additional cases.

This document preserves the original LL recovery baseline. The subsequent
[recovery-boundary increment](RecoveryBoundaries.md) improves synchronization
and paragraph preservation. The next [environment-name increment](EnvironmentNames.md)
validates complete CST pairs. The [protected-text increment](ProtectedText.md)
adds verbatim and URL lexical islands. [Native parser-state reuse](ParserStateReuse.md)
now skips unchanged clean rule completions. Recovery-state reuse and remaining
coverage/latency gaps remain adoption gates; the production delimiter parser is retained.

## Base and reproduction

This experiment is based on LaTeX-LanguageKit 0.2.0 at `ead59d6`. The
reference parser implementation still matches that commit; newer project and
LSP APIs are outside this comparison. The LL dependency belongs to the experiment
executable. To reproduce this original baseline, use a clean checkout of the
`0.3.0` experiment release; the commands below produce the follow-up when run
from the current checkout.

```sh
swift test -c release
swift run -c release latex-grammar-experiment /tmp/latex-ead59d6-experiment
```

The executable writes a validated standard `LanguageExperimentBundle` to
`experiment.json` and quality observations to `observations.json`.
The recorded compact results are [Observations.json](Observations.json).
The bundle includes full source snapshots, grammar identities, candidate
tokens, diagnostics, source-located repairs, reuse evidence and timings.
Its metadata explicitly identifies reference commit `ead59d6`.

## Grammar and corpus

[LaTeXCore.grammar](../../Sources/LaTeXGrammarExperiment/Resources/LaTeXCore.grammar)
is read by GrammarParser, lowered by StandardNotation, tokenized by
GrammarDrivenLexer and parsed through LLParser.parseWithRecovery.

The compact core covers nested groups, formatting commands, fractions,
environments, comments, escaped commands and four math delimiter pairs.
Environment names are generic text and require a language-owned matching
check. Macro expansion, verbatim environments and full TeX semantics lie
outside this trial.

The corpus contains 11 compact edit sequences and four scaled prose cases.
Each has an initial source, an interrupted edit and restoration of the source.
Nine measured replays follow two warmups, for 90 exported runs and 990
engine-versus-fresh comparisons. All 30 valid snapshots per engine are
accepted. The recreated experiment reproduces all 90 prior quality
observations.

## Recovery quality

On the 15 interrupted snapshots, applying repairs exactly restores the
initial source in 9 reference cases and 1 LL case. The reference retains
the following paragraph in all 15 cases; LL retains it in 14.

| Case | Reference parser | LL grammar |
|---|---|---|
| Nested group, fraction, Unicode/CRLF group | Inserts before the next line | Inserts at EOF |
| Unclosed inline math | Closes at the line boundary | Rejects after recovery |
| Unclosed display math | Inserts at EOF | Rejects with zero repairs |
| Missing environment closer | Inserts a named closer at EOF | Inserts an incomplete end command |
| Mismatched environment name | Emits a repair | Accepts the mismatch |
| Partially typed environment closer | Emits a brace and another named closer | Inserts one brace at the intended position |
| Unexpected closing brace | Exports no repair | Discards the following paragraph |

Insertion spellings, exact source restoration, following-paragraph retention
and cost are independent observations. Source restoration uses byte equality
with the initial snapshot; alternative valid repairs can fail that strict
criterion. Paragraph retention means the `TAIL` marker survives in tree
leaves. Insertions and deletions cost one; skips cost the skipped token count.
A rejected parse can export zero repairs.

The reference API supplies insertion repairs and syntax nodes. Its recorded
accepted status means it exported no insertion repairs. Its token snapshot
is marked unavailable in metadata.

## Incrementality and timing

The LL candidate reuses lexer tokens, then performs a complete LL parse.
Only token reuse is published for it. The reference publishes syntax-node
checkpoint reuse. Each engine is independently checked against a fresh
instance after every snapshot, including syntax and recovery.

Measurements include lexer update, token adaptation and parsing. Grammar
construction, edit inference, fresh checks and bundle encoding run outside
the timed boundary. Engine order is LL followed by reference. The rerun used
release mode, Swift 6.1.2 and x86_64 macOS 15.7.4.

The scaled fixtures repeat long prose lines around one formatting command.
They contain fewer tokens than the earlier ModEdit short-line fixtures.
The table reports the median interrupted-update time and generated LL tokens.

| Fixture | Position | Reference | LL grammar | LL generated tokens |
|---|---:|---:|---:|---:|
| 64 KiB | 10% | 0.228 ms | 34.234 ms | 3 |
| 64 KiB | 90% | 0.160 ms | 32.814 ms | 3 |
| 256 KiB | 10% | 0.562 ms | 127.568 ms | 3 |
| 256 KiB | 90% | 0.309 ms | 136.998 ms | 3 |

These measurements cover the parser update boundary. Window scheduling,
highlighting and preview rendering have their own ModEdit benchmark.

## Original adoption gates

1. Validate environment names in the kit.
2. Add language-supplied synchronization boundaries to shared recovery and
   verify repair positions and preservation of the following paragraph.
3. Adopt LL region caching or native checkpoints and publish distinct parser
   reuse evidence.
4. Rerun this corpus before changing the editor engine.

The partial-environment and unexpected-closer cases also identify concrete
reference-parser improvements.

## Repeated public-release comparison

The [step-5 repeat campaign](RepeatedComparison.md) reruns the same corpus three
times against public LL-Parsing 0.5.4, checking each quality observation and
parser-work counter against the saved native-reuse baseline.
