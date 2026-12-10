# Repeated LaTeX comparison campaign

> Historical campaign. See the [current adoption decision](AdoptionDecision.md).
> Older metadata labels the reference as 0.2.0/`ead59d6`, but the executable
> compiles the checkout’s reference source; source hashes identify the measured
> implementation. The new adoption runner records that distinction explicitly.
> Use the original checkout to reproduce these archived counts and timings;
> the current corpus and adoption runner include additional cases.

This increment repeats the step-4 corpus against the published LL-Parsing 0.5.4
release. It does not change the grammar, parser policy, corpus or production
editor engine. Earlier observation files are preserved.

## Result

All three public-release campaigns passed: **396 exported runs and 4,356
engine-versus-fresh comparisons**. Every quality observation and LL reuse counter
matches the saved parser-state reuse baseline. The six repeat-runner regression
tests also pass. Parser/grammar/editor source and dependency pins are unchanged.

Each individual campaign has the following quality results:

| Measure | LL grammar candidate | Reference delimiter parser |
|---|---:|---:|
| Valid snapshots accepted | 48/48 | 42/48 |
| Interrupted sources exactly restored by repairs | 14/18 | 10/18 |
| Expected insertion spellings matched | 17/18 | 15/18 |
| TAIL marker present in interrupted trees | 18/18 | 18/18 |

Reference acceptance means its API exported no insertion repairs. The six valid
protected-text snapshots still elicit repairs in that parser. TAIL presence is a
leaf-membership measure, with the scope limitations discussed below.

| Valid local edit | Incremental median | Range of campaign medians | Fresh full-update median |
|---|---:|---:|---:|
| 64 KiB, 10% | 3.42 ms | 3.29–3.68 ms | 40.38 ms |
| 64 KiB, 90% | 10.49 ms | 9.88–10.75 ms | 41.40 ms |
| 256 KiB, 10% | 12.49 ms | 12.16–13.11 ms | 168.57 ms |
| 256 KiB, 90% | 40.57 ms | 37.76–41.60 ms | 167.58 ms |

The earlier single-run medians were 4.18, 12.82, 14.87 and 46.48 ms respectively.
The repeat confirms the correctness/work result; timing differences demonstrate
why the first run was not a latency guarantee. In the largest late-edit fixture,
the update remains about 38–42 ms before editor scheduling and rendering.

[RepeatedComparison.json](RepeatedComparison.json) preserves the compact summary,
source/dependency provenance and raw-artifact hashes. Full raw bundles are in
`/tmp/latex-comparison-repeat-20261207/run-1` through `run-3` for this execution.
No production-engine switch is made by this increment.

## Method

`Scripts/repeat-grammar-campaign.py` builds the release executable once, verifies
that the LL checkout matches the public resolved dependency, and runs three
independent campaigns. Each repeats the same 22 histories with two warmups and
nine measured replays. Every snapshot is compared with an independent stateless
LL parse and a fresh reference parse. LL/reference CST shapes are not required
to match each other: each incremental engine must match its own fresh result.

The repeat runner compares every scenario/step/engine row with the saved
`ParserReuseObservations.json`: status, expected and actual insertions, repair
cost, exact source restoration, TAIL membership, and all LL work counters.
Missing or duplicate rows fail the campaign. Timing variation is descriptive,
not a pass/fail threshold. Six runner regression tests cover matching inputs, changed statuses and work
counts, missing/duplicate rows, timing-only changes and median aggregation.

The summary records dependency revisions, source-file hashes, source commit,
environment/policy metadata and hashes of each raw bundle and observations file.
Raw bundles stay in the generated output directory. The checked-in summary is
compact evidence; it does not replace the full reproduction output.

## Reproduce

From the LaTeX-LanguageKit checkout:

```sh
python3 Scripts/test_repeat_grammar_campaign.py
python3 Scripts/repeat-grammar-campaign.py --output /tmp/latex-comparison-new
```

The destination must not already exist, so a new campaign cannot overwrite old
evidence. `--repeats` defaults to three. No local package overrides are needed.

## Reading the timings

Each campaign exports the median of nine measured updates. The repeat summary
reports the minimum, median and maximum of those campaign medians. These are not
raw-keystroke percentiles or guarantees. Engine construction, edit inference,
comparison and encoding are excluded; LL update time includes lexing, session
bookkeeping, parsing/CST materialization and environment validation.

The fresh baseline includes a full lexer and stateless LL parse. Its ratio with
the incremental path measures the combined update path, not isolated parser
speedup. The reference delimiter parser has different coverage and recovery
behavior; its lower latency alone does not establish equivalent functionality.
Engine order is fixed and the measurements are local to the recorded machine.

## Adoption limits

Exact repair restoration still fails in four LL corpus cases: display-dollar,
missing environment end, unexpected closer, and comment-and-escape. Exact byte
restoration is intentionally strict: harmless remaining whitespace can fail it.
TAIL membership does not prove that following prose escaped an unfinished math
scope; in verbatim fixtures it deliberately remains inside the literal body.

The shared session reuses clean completions, not recovered parser state. The
small scripted histories do not establish long-session memory stability,
arbitrary TeX conformance, or ModEdit's whole editing-loop latency. Production
adoption should remain a separate decision after the remaining recovery/scope
cases and an explicit interaction budget are settled.
