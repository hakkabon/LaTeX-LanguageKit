#!/usr/bin/env python3
"""Produce a fail-closed adoption decision from repeated fresh-checked runs.

A successful command means the experiment/report is valid, not that the engine
is eligible. Timings describe the recorded host. Missing native LL integration
proof remains a blocker; parser-only timings cannot substitute for that proof.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
POLICY = ROOT / 'Experiments/LaTeXCore/AdoptionPolicy.json'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_hashes():
    files = list((ROOT / 'Sources/LaTeXGrammarExperiment').rglob('*'))
    files += list((ROOT / 'Sources/LaTeXLanguage').rglob('*.swift'))
    files += [ROOT / 'Package.swift', ROOT / 'Package.resolved', POLICY, Path(__file__)]
    return {str(p.relative_to(ROOT)): digest(p) for p in sorted(files) if p.is_file()}


def assess(histories, policy, window=None):
    if not histories:
        raise ValueError('No repeated observations')
    indexed = []
    # Compare correctness and work, not timings, across independent replays.
    fields = ['status', 'shouldAccept', 'insertions', 'expectedInsertions', 'repairIntentMatches',
              'repairsRestoreInitialSource', 'followingParagraphRetained', 'cost', 'reusedRules',
              'rebuiltRules', 'reusedParserTokens', 'recoveryFallback', 'repairedAccepted',
              'followingParagraphScopes', 'expectedFollowingScopes', 'diagnosticCount']
    for rows in histories:
        table = {(r['scenario'], r['step'], r['engine']): r for r in rows}
        if len(table) != len(rows):
            raise ValueError('Duplicate observation')
        if indexed:
            if table.keys() != indexed[0].keys():
                raise ValueError('Repeated corpus changed')
            for key, row in table.items():
                if any(row.get(f) != indexed[0][key].get(f) for f in fields):
                    raise ValueError(f'Repeated quality/work changed: {key}')
        indexed.append(table)
    rows = [r for r in histories[0] if r['engine'] == 'll']
    if not rows or not any(r['shouldAccept'] for r in rows) or not any(not r['shouldAccept'] for r in rows):
        raise ValueError('No LL observations')
    def check(failures):
        return dict(passed=not failures, failures=failures)
    checks = {}
    checks['validRecognition'] = check([r['scenario'] for r in rows if r['shouldAccept'] and (r['status'] != 'accepted' or r.get('diagnosticCount') != 0)])
    checks['repairAcceptance'] = check([r['scenario'] for r in rows if not r['shouldAccept'] and r.get('repairedAccepted') is not True])
    checks['continuationRetained'] = check([r['scenario'] for r in rows if not r['followingParagraphRetained']])
    scoped = [r for r in rows if r['step'] == 1 and r.get('expectedFollowingScopes') is not None]
    missing = set(policy['requiredScopeScenarios']) - {r['scenario'] for r in scoped}
    scope_failures = [dict(scenario=r['scenario'], expected=r['expectedFollowingScopes'], actual=r.get('followingParagraphScopes'))
                      for r in scoped if r.get('followingParagraphScopes') != r['expectedFollowingScopes']]
    scope_failures += [dict(scenario=name, reason='Missing scope oracle') for name in sorted(missing)]
    checks['continuationScope'] = check(scope_failures)
    budgets = []
    for name, limit in policy['candidateUpdateP95Milliseconds'].items():
        samples = [table.get((name, 1, 'll'), {}).get('updateP95Nanoseconds') for table in indexed]
        measured = all(isinstance(v, int) and v >= 0 for v in samples)
        worst = max(samples) / 1e6 if measured else None
        budgets.append(dict(scenario=name, limitMilliseconds=limit, worstRepeatP95Milliseconds=worst,
                            passed=measured and worst <= limit))
    checks['candidateParserBudget'] = dict(passed=all(x['passed'] for x in budgets), fixtures=budgets)
    # The candidate returns a generic LL tree, not the linear LaTeXSyntax used
    # by preview, labels, outlines, selection and recovery UI. No adapter/window
    # campaign for that path exists in this trial. Do not invent a green flag.
    checks['rendererAndServicesParity'] = dict(passed=False, reason='No production LaTeXSyntax projection/consumer parity evidence')
    checks['candidateWindowBudget'] = dict(passed=False, reason='No integrated LL editor-window measurement')
    reference_window = []
    if window:
        for position in [10, 90]:
            for stage, limit in policy['windowP95Milliseconds'].items():
                row = next((x for x in window if x['position'] == position and x['stage'] == stage), None)
                reference_window.append(dict(position=position, stage=stage, limitMilliseconds=limit,
                                             p95Milliseconds=row['p95Milliseconds'] if row else None,
                                             passed=row is not None and row['p95Milliseconds'] <= limit))
    # Byte restoration remains visible without overriding safe repairs that
    # preserve whitespace or correctly reclassify the user's changed syntax.
    interrupted = [r for r in rows if not r['shouldAccept']]
    return dict(decision='adopt-ll' if all(x['passed'] for x in checks.values()) else 'retain-reference',
                checks=checks, referenceWindow=reference_window,
                exactByteRestoration=dict(restored=sum(r['repairsRestoreInitialSource'] for r in interrupted), total=len(interrupted)),
                recoveryFallbackCases=sorted({r['scenario'] for r in interrupted if r.get('recoveryFallback')}))


def parse_window(path):
    rows = []
    pattern = r'WINDOW tex @(\d+)% (source|Problems|preview) (\d+)/60 median ([\d.]+) ms p95 ([\d.]+) ms'
    for position, stage, count, median, p95 in re.findall(pattern, path.read_text()):
        rows.append(dict(position=int(position), stage=stage, samples=int(count), medianMilliseconds=float(median), p95Milliseconds=float(p95)))
    if len(rows) != 6 or any(r['samples'] != (60 if r['stage'] == 'source' else 20) for r in rows):
        raise ValueError('Incomplete production-window benchmark')
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--repeats', type=int, default=3)
    parser.add_argument('--window-log', type=Path)
    args = parser.parse_args()
    if args.repeats < 2:
        raise ValueError('At least two independent campaigns are required')
    args.output.mkdir(parents=True, exist_ok=False)
    subprocess.run(['swift', 'build', '-c', 'release', '--jobs', '2', '--product', 'latex-grammar-experiment'], cwd=ROOT, check=True)
    binary = Path(subprocess.check_output(['swift', 'build', '-c', 'release', '--show-bin-path'], cwd=ROOT, text=True).strip()) / 'latex-grammar-experiment'
    state = json.loads((ROOT / '.build/workspace-state.json').read_text())
    if any(d['state']['name'] == 'edited' for d in state['object']['dependencies']):
        raise ValueError('Adoption evidence requires public dependencies, not package edits')
    before = source_hashes()
    policy = json.loads(POLICY.read_text())
    if policy.get('schemaVersion') != 1:
        raise ValueError('Unsupported adoption policy')
    histories, archives, metadata = [], [], None
    comparisons = 0
    for repeat in range(1, args.repeats + 1):
        destination = args.output / f'run-{repeat}'
        with (args.output / f'run-{repeat}.log').open('w') as log:
            subprocess.run([str(binary), str(destination)], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True)
        bundle = json.loads((destination / 'experiment.json').read_text())
        rows = json.loads((destination / 'observations.json').read_text())
        current = bundle['metadata']
        if bundle['id'] != 'latex-core-ll-adoption-v6':
            raise ValueError('Wrong campaign executable/schema')
        if current['buildConfiguration'] != 'release' or int(current['iterations']) < policy['minimumMeasuredUpdates']:
            raise ValueError('Insufficient optimized measurements')
        if metadata is not None and metadata != current:
            raise ValueError('Campaign environment changed')
        metadata = current
        if len(bundle['runs']) != len(rows):
            raise ValueError('Observation/bundle counts differ')
        for row, run in zip(rows, bundle['runs']):
            if run['id'] != f"{row['scenario']}.{row['step']}.{row['engine']}":
                raise ValueError('Observation/run identity mismatch')
            # Lexical diagnostics also invalidate a nominally accepted parse.
            row['diagnosticCount'] = len(run['diagnostics'])
        comparisons += len(rows) * (int(current['iterations']) + int(current['warmups']))
        histories.append(rows)
        archives.append(dict(run=repeat, experimentSHA256=digest(destination / 'experiment.json'), observationsSHA256=digest(destination / 'observations.json')))
    if before != source_hashes():
        raise ValueError('Sources changed during measurement')
    window = parse_window(args.window_log) if args.window_log else None
    report = assess(histories, policy, window)
    if args.window_log:
        editor = ROOT.parent / 'ModEdit'
        report['referenceWindowProvenance'] = dict(
            gitBase=subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=editor, text=True).strip(),
            sourceFiles={str(p.relative_to(editor)): digest(p) for p in sorted((editor / 'Sources').rglob('*.swift'))},
            benchmarkSHA256=digest(editor / 'Tests/ModEditTests/EditingLoopBenchmark.swift'),
            optimizedTestExecutableSHA256=digest(editor / '.build/release/ModEditPackageTests.xctest/Contents/MacOS/ModEditPackageTests'),
            buildDescriptionSHA256=digest(editor / '.build/release/description.json'),
            invocation='MODEDIT_BENCHMARK=1 swift test -c release --skip-build --filter measureWindowEditingLoop',
            dependencies=json.loads((editor / 'Package.resolved').read_text())['pins'])
    report.update(schemaVersion=1, policy=policy, executableSHA256=digest(binary), repeats=args.repeats, freshComparisons=comparisons,
                  exportedRuns=sum(map(len, histories)), sourceFiles=before,
                  gitBase=subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
                  dependencies=json.loads((ROOT / 'Package.resolved').read_text())['pins'], environment=metadata, archives=archives,
                  windowLogSHA256=digest(args.window_log) if args.window_log else None)
    (args.output / 'adoption.json').write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n')
    print(f"Decision: {report['decision']}; {comparisons} fresh comparisons; {args.output / 'adoption.json'}")


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        print(f'Adoption campaign failed: {error}', file=sys.stderr)
        sys.exit(1)
