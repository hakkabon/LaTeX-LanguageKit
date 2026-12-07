#!/usr/bin/env python3
"""Repeat the published-dependency campaign; fail on quality/work regressions.

Raw bundles stay in the output directory. The compact summary is suitable for
version control; timings are descriptive and never used as a flaky pass/fail gate.
"""
import argparse
import hashlib
import json
from pathlib import Path
import statistics
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / 'Experiments/LaTeXCore/ParserReuseObservations.json'
QUALITY = ('status', 'shouldAccept', 'insertions', 'expectedInsertions',
           'repairIntentMatches', 'repairsRestoreInitialSource',
           'followingParagraphRetained', 'cost')
WORK = ('reusedRules', 'rebuiltRules', 'reusedParserTokens', 'recoveryFallback')


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def indexed(rows):
    result = {}
    for row in rows:
        key = (row['scenario'], row['step'], row['engine'])
        if key in result:
            raise ValueError(f'duplicate observation: {key}')
        result[key] = row
    return result


def validate(rows, baseline):
    """Require exact corpus identity, not just matching aggregate totals."""
    actual, expected = indexed(rows), indexed(baseline)
    if actual.keys() != expected.keys():
        raise ValueError('campaign scenario/step/engine set differs from baseline')
    for key, row in actual.items():
        for field in QUALITY + (WORK if row['engine'] == 'll' else ()):
            if row.get(field) != expected[key].get(field):
                raise ValueError(f'{key}: {field}: {row.get(field)!r} != {expected[key].get(field)!r}')
    return actual


def distribution(values):
    # Each input is already the median of nine measured updates. Do not call
    # this an individual-keystroke percentile or pool it with raw timings.
    return dict(min=min(values), median=statistics.median(values), max=max(values))


def output(command):
    return subprocess.check_output(command, cwd=ROOT, text=True).strip()


def run(args):
    if args.repeats < 1:
        raise ValueError('repeats must be positive')
    destination = args.output.resolve()
    destination.mkdir(parents=True, exist_ok=False)  # never overwrite evidence
    baseline = json.loads(BASELINE.read_text())
    with (destination / 'build.log').open('w') as log:
        subprocess.run(['swift', 'build', '-c', 'release', '--product', 'latex-grammar-experiment'],
                       cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True)
    binary = Path(output(['swift', 'build', '-c', 'release', '--show-bin-path'])) / 'latex-grammar-experiment'
    lock = json.loads((ROOT / 'Package.resolved').read_text())
    pins = {pin['identity']: pin for pin in lock['pins']}
    ll = pins['ll-parsing']
    if ll['state']['version'] != '0.5.4' or ll['kind'] != 'remoteSourceControl':
        raise ValueError('campaign requires published LL-Parsing 0.5.4')
    checkout = ROOT / '.build/checkouts/LL-Parsing'
    resolved = output(['git', '-C', str(checkout), 'rev-parse', 'HEAD'])
    if resolved != ll['state']['revision']:
        raise ValueError('LL checkout differs from public dependency pin')
    if '.package(path:' in (ROOT / 'Package.swift').read_text():
        raise ValueError('local package override is not a standalone campaign')

    histories = []
    archives = []
    metadata = None
    comparisons = 0
    exported = 0
    for number in range(1, args.repeats + 1):
        folder = destination / f'run-{number}'
        print(f'Running comparison campaign {number}/{args.repeats}', flush=True)
        with (destination / f'run-{number}.log').open('w') as log:
            subprocess.run([str(binary), str(folder)], cwd=ROOT, stdout=log,
                           stderr=subprocess.STDOUT, check=True)
        bundle_path = folder / 'experiment.json'
        observations_path = folder / 'observations.json'
        bundle = json.loads(bundle_path.read_text())
        rows = json.loads(observations_path.read_text())
        histories.append(validate(rows, baseline))
        current = bundle['metadata']
        if current['buildConfiguration'] != 'release' or current['llMinimumVersion'] != '0.5.4':
            raise ValueError('unexpected campaign build/dependency metadata')
        if metadata is not None and current != metadata:
            raise ValueError('environment or campaign policy changed between repeats')
        metadata = current
        if len(bundle['runs']) != len(rows):
            raise ValueError('bundle/observation run counts differ')
        exported += len(rows)
        comparisons += len(rows) * (int(current['iterations']) + int(current['warmups']))
        archives.append(dict(run=number, bundleSHA256=digest(bundle_path),
                             observationsSHA256=digest(observations_path)))

    results = []
    for key, first in histories[0].items():
        row = {field: first[field] for field in ('scenario', 'step', 'engine') + QUALITY}
        if first['engine'] == 'll':
            row.update({field: first[field] for field in WORK})
            row['freshMedianNanoseconds'] = distribution([h[key]['freshMedianNanoseconds'] for h in histories])
        row['medianNanoseconds'] = distribution([h[key]['medianNanoseconds'] for h in histories])
        results.append(row)
    # Fingerprint executable inputs, not unrelated documentation or this runner.
    sources = sorted((ROOT / 'Sources/LaTeXGrammarExperiment').rglob('*'))
    sources += sorted((ROOT / 'Sources/LaTeXLanguage').rglob('*.swift'))
    sources += [ROOT / 'Package.swift']
    summary = dict(schemaVersion=1, campaignID='latex-core-ll-state-reuse-v5-repeat',
                   repeats=args.repeats, exportedRuns=exported, freshComparisons=comparisons,
                   baselineSHA256=digest(BASELINE), qualityAndWorkMatchBaseline=True,
                   sourceCommit=output(['git', 'rev-parse', 'HEAD']),
                   sourceFiles={str(p.relative_to(ROOT)): digest(p) for p in sources if p.is_file()},
                   dependencies=lock['pins'], environment=metadata,
                   timingStatistic='Range and median of per-campaign medians; not raw-sample percentiles',
                   archives=archives, observations=results)
    (destination / 'summary.json').write_text(json.dumps(summary, indent=2, ensure_ascii=False) + '\n')
    print(f'Passed {comparisons} fresh comparisons and exact baseline checks; summary: {destination / "summary.json"}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True, help='new evidence directory (must not exist)')
    parser.add_argument('--repeats', type=int, default=3)
    args = parser.parse_args()
    try:
        run(args)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f'Comparison campaign failed: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
