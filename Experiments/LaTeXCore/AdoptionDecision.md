# LaTeX grammar adoption decision

**2026-12-10: retain the production `LaTeXParser` for this release.** The LL
candidate remains an optional experiment. This decision settles the current
default; it does not require another parser switch, package release or ModEdit
feature flag.

The [machine-readable decision](AdoptionDecision.json) records the checked
policy, three independent optimized campaigns, source/dependency fingerprints,
and the production editor-window benchmark. The [policy](AdoptionPolicy.json)
was fixed before the final measurements. It sets engineering targets for this
trial, not universal performance guarantees.

## What improved in the candidate

- Unclosed display math recovers at an explicit blank paragraph. A single line
  break remains legal inside display math, and a paired multiline construct is
  not cut short. CRLF cannot backtrack into two paragraph breaks.
- Missing environment END actions become applicable `\end{name}` edits using
  the opening name from the grammar CST, including nested environments.
- Closers are anchored before intervening comment trivia so `%` cannot hide
  the repair. The lexer supplies those ranges.
- Inline `\verb`/`\verb*` examples are protected; reserved command names require
  word boundaries; starred section commands are recognized.
- Experiment edit inference distinguishes canonically equivalent Unicode
  spellings so incremental ranges match a fresh parse.

These changes belong to the experiment, not the production parser. LL owns
structural recovery and state reuse; LaTeX owns names, protected text and
synchronization policy. No TeX-specific recovery implementation was added to
ModEdit or LL-Parsing.

## Correctness and scope

The corpus contains 21 small scenarios plus eight 64/256 KiB scaling scenarios.
Every history has three steps, replayed with two warmups and nine measured
iterations. Each engine's incremental result is compared with its own independent
fresh parse at every step. Three campaigns produce 522 exported runs and
5,742 fresh comparisons.

All valid candidate samples are accepted without diagnostics. Every interrupted
sample's projected repair is accepted by a fresh candidate parse without lexical
diagnostics. All retain the sentinel following text. However,
`math-environment-paragraph` retains that text **inside the unclosed environment**
instead of returning it to root scope. Continuation membership alone would have
missed this failure; the new scope oracle keeps the adoption gate red.

Single-newline display math and unclosed verbatim blocks remain inherently
ambiguous continuation cases in this compact profile; they are not treated as
proof that paragraph recovery works. The explicit blank-paragraph fixtures
exercise that requirement directly. This trial is not full TeX conformance.

Exact restoration of the original source is descriptive evidence, not the repair
acceptance gate. Deleting a stray `}` can correctly preserve a surrounding space;
removing an escape can intentionally change the syntax. A repair must produce
recognized source and preserve the expected scope, rather than silently recreate
the author's previous bytes. In this campaign 17 of 22 interrupted cases restore
the original bytes exactly; all 22 produce freshly accepted repaired source.

## Measurements

| Candidate update | Worst repeat p95 | Budget | Pass |
| --- | ---: | ---: | :---: |
| reuse-64KiB-10percent | 28.1 ms | 16 ms | No |
| reuse-64KiB-90percent | 30.3 ms | 16 ms | No |
| reuse-256KiB-10percent | 16.9 ms | 32 ms | Yes |
| reuse-256KiB-90percent | 123.8 ms | 32 ms | No |
| scale-64KiB-10percent | 246.3 ms | 50 ms | No |
| scale-64KiB-90percent | 62.2 ms | 50 ms | No |
| scale-256KiB-10percent | 349.0 ms | 100 ms | No |
| scale-256KiB-90percent | 481.3 ms | 100 ms | No |

Candidate budgets use the worst repeat’s nearest-rank p95 of nine timed
updates. With nine samples that percentile is the maximum; these conservative
small-sample figures are not a claim about a population latency distribution.
There are substantial tail spikes across repeats; these host-qualified timing
gates are a screening result, not a deterministic speed guarantee. The scope
and missing-integration blockers hold independently of timing variance.

The current production editor also passed the optimized 64 KiB window trial:

| Edit position | Source draw p95 | Problems p95 | Preview p95 |
| --- | ---: | ---: | ---: |
| 10% | 42.7 ms | 249.0 ms | 398.4 ms |
| 90% | 32.5 ms | 233.7 ms | 374.9 ms |
| Budget | 50 ms | 350 ms | 500 ms |

All 60 source updates were drawn. Problems and preview each published 20 of 60
updates through normal debounce. The report fingerprints the optimized test
executable, editor sources, benchmark and resolved dependencies. Parser fixtures
and native window fixtures differ; their times must not be added or interpreted
as a direct speedup comparison. No LL editor-window measurement exists yet.

## Why the default stays unchanged

The compound environment production ends in `END <name>`; the current generic
LL boundary interface handles terminal-delimited scopes. Closing math environments
at paragraph boundaries needs a language-owned policy with suitable shared LL
support. Blanket paragraph closure would damage valid prose environments.

Clean completed-rule reuse is real, but unmatched boundaries still force a
recovery fallback and recovered parses do not seed reusable completions. The
large interrupted-document results exceed the policy; a high reuse count is
not enough to establish bounded latency. Returned trees and environment
validation also contribute work beyond the reused parser rules.

The candidate returns a generic LL CST. It does not yet provide the production
`LaTeXSyntax` projection used by rendered editing, preview, outline, structural
selection/folding, labels, citations and recovery UI. Renderer/service parity
and the candidate's native window budget therefore remain explicitly unproven,
even if parser-only gates eventually pass.

## Re-entry conditions

1. Fix the math-environment continuation case using shared boundary machinery
   and LaTeX-owned environment policy; preserve valid nested and multiline cases.
2. Bound malformed-update work and late-edit clean-update cost. Extend shared
   parser reuse only where this corpus demonstrates a need; keep incremental
   versus fresh equivalence and repair/scope checks mandatory.
3. Project the candidate tree into the kit's public syntax contract with source,
   trivia, repair and semantic fidelity. Differential consumer tests must cover
   the existing editor features before replacing their input.
4. Run that integrated path through the same optimized window benchmark. Adopt
   only when correctness, scope, consumer parity and interaction budgets all
   pass; keep the tested production path until then.

## Reproduce

```sh
swift test --jobs 2
python3 Scripts/test_latex_adoption.py
python3 Scripts/test_repeat_grammar_campaign.py
python3 Scripts/latex-adoption.py --output /tmp/latex-adoption-new \
  --window-log /tmp/latex-window.log
```

Produce the window log first from the sibling ModEdit checkout, without concurrent
builds or measurements:

```sh
swift test -c release --jobs 2 --filter '^$'
MODEDIT_BENCHMARK=1 swift test -c release --skip-build \
  --filter measureWindowEditingLoop > /tmp/latex-window.log 2>&1
```

The adoption command builds its own optimized executable and requires a new
output directory. It rejects source drift, changed repeated quality/work results,
incomplete window data and edited package dependencies. It exports the raw
experiment bundles and observations alongside `adoption.json`; their hashes
are retained in the checked-in decision. Exit zero means the report is valid,
not that its decision is adoption. Raw timing artifacts stay outside the repo.

Historical reports retain their original counts and measurements. Their old
reference label `0.2.0@ead59d6` was misleading: the executable compiled the
checkout's reference source. This campaign identifies the compiled reference
and records source hashes instead of claiming a frozen historical binary.
