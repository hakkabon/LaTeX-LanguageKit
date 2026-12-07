# LaTeX grammar recovery boundaries

This increment supplies grammar-owned synchronization policy to shared
LL-Parsing recovery. The editor and language server continue to use the
production LaTeX parser. This is a candidate-quality improvement, not an engine
switch or a claim of native LL parser-state reuse.

## Implementation

`LLRecoveryBoundary` names a delimited grammar scope, its opener/closer and
synchronization terminals. LL-Parsing indexes pairs, tracks active scopes and
unwinds only unmatched scopes. It preserves real enclosing closers and never
consumes the synchronization token. Matched children shield legal multiline
content. A panic-mode scan stops at the same boundaries, including EOF, even
when the grammar's FIRST/FOLLOW sets do not contain them. Optional deletion of
unmatched closers retries prediction so a following paragraph is not discarded.
Existing parseWithRecovery overloads retain their default behavior.

The LaTeX experiment declares groups and inline math recoverable at BREAK/EOF;
display math closes at EOF. Named inline/display productions identify scopes
without putting LaTeX vocabulary inside LL-Parsing. Inline productions now admit
line breaks when their delimiters are actually paired. Language-owned environment
name validation and opaque verbatim/URL bodies are still separate future work.

Focused tests check source restoration, original UTF-16/CRLF positions, ordered
nested insertions, valid multiline constructs, enclosing closers, preservation
of valid children inside incomplete parents, and the TAIL leaf's ancestors.
Thus retaining TAIL inside a damaged formatting or inline-math scope cannot
silently pass the paragraph-preservation tests.

## Measurement

The original fifteen scenarios are unchanged: eleven compact interrupted-edit
sequences and four scaled prose cases, each with valid/broken/restored snapshots.
Nine measured replays follow two warmups. The command exports 90 runs and checks
990 engine-versus-fresh results (including syntax and recovery). The old
[Observations.json](Observations.json) is retained as the baseline. The new
[BoundaryObservations.json](BoundaryObservations.json) records the follow-up.

Strict restoration compares repaired UTF-8 bytes with the original valid source.
It is not a complete validity metric: deleting an extra brace can leave a space,
and an alternative valid repair can differ from the original. The campaign's
`followingParagraphRetained` measures the presence of TAIL in tree leaves;
scoped preservation for groups/inline math is checked separately by the tests.
Timing covers lexing, token adaptation, delimiter indexing and full LL parsing.
Reference timings in the same run provide context; historical timings are not
performance thresholds.

| Interrupted-input outcome | Original LL | Boundary-aware LL | Reference, current run |
|---|---:|---:|---:|
| Repairs exactly restore original source | 1/15 | 10/15 | 9/15 |
| Following TAIL marker retained | 14/15 | 15/15 | 15/15 |

All 30 valid snapshots per engine are accepted. The boundary-aware LL candidate
recovers 14 interrupted snapshots; the environment-name mismatch is still
incorrectly accepted. Environment closing-name synthesis remains incomplete.
Display math recovers with an EOF closer, which can include following prose in
that display scope; it is not claimed as paragraph-scope parity. Stray-closer
deletion retains TAIL but can leave a space, so it need not restore original
bytes. These limitations prevent a production-adoption claim.

| Scaled fixture | Reference median update | LL median update |
|---|---:|---:|
| scale-64KiB-10percent | 0.219 ms | 31.623 ms |
| scale-64KiB-90percent | 0.159 ms | 33.161 ms |
| scale-256KiB-10percent | 0.582 ms | 125.829 ms |
| scale-256KiB-90percent | 0.350 ms | 132.010 ms |

## Reproduce and release

Publish the tested **LL-Parsing 0.5.3** patch first. The LaTeX manifest requires
that version for the new opt-in API. Temporary local mirrors are used only for
candidate testing and must not enter source control or normal release builds.
The working LL manifest matches the existing published dependency declarations;
it no longer relies on sibling checkouts.

```sh
swift test
swift run -c release latex-grammar-experiment /tmp/latex-recovery-boundaries
```

The output directory contains the validated experiment bundle with environment,
grammar identity, policy and reuse metadata, plus compact observations. Parser
reuse remains zero: only lexer token reuse is claimed for the LL candidate.
Environment names, protected literal bodies, native parser reuse and an agreed
editing-latency budget remain gates before production adoption.

## Environment-name follow-up

The results above remain the boundary-only baseline. See [EnvironmentNames.md](EnvironmentNames.md) for the subsequent language-owned CST name validation. LL-Parsing 0.5.3 is now publicly available.
