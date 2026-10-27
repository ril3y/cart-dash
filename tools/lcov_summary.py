#!/usr/bin/env python3
"""Summarise lcov.info files per package and per file (no dependencies).

Usage:
  tools/lcov_summary.py [--files] [--json OUT] NAME=PACKAGE_DIR=LCOV_FILE ...

For each package, lines found/hit come from the lcov file. Dart and Flutter
only report files that some test loaded, so every lib/**.dart file missing
from the report is listed as "never loaded" with an estimated count of
executable lines (statements: lines ending in ';', '{' or '=>' outside
comments). The "incl. unloaded" column folds those estimates in; it is an
estimate, the lcov column is exact for what it covers.

Writes Markdown to stdout. --files adds a per-file table per package.
--json writes the numbers for scripts (tools/coverage.sh keeps one per run).
"""

import json
import os
import re
import sys


def parse_lcov(path, pkg_dir):
    """{relative lib path: (found, hit)} from one lcov file."""
    files = {}
    if not os.path.exists(path):
        return files
    sf, found, hit = None, 0, 0
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line.startswith('SF:'):
                sf, found, hit = line[3:], 0, 0
            elif line.startswith('DA:'):
                found += 1
                if int(line[3:].split(',')[1]) > 0:
                    hit += 1
            elif line == 'end_of_record' and sf is not None:
                rel = sf
                if os.path.isabs(rel):
                    rel = os.path.relpath(rel, pkg_dir)
                # flutter test writes lib/..., dart test absolute paths.
                f0, h0 = files.get(rel, (0, 0))
                files[rel] = (f0 + found, h0 + hit)
                sf = None
    return files


_statement = re.compile(r'(;|\{|=>)\s*$')


def estimate_lines(path):
    n = 0
    in_block = False
    with open(path, encoding='utf-8', errors='replace') as f:
        for raw in f:
            line = raw.strip()
            if in_block:
                if '*/' in line:
                    in_block = False
                continue
            if line.startswith('/*'):
                in_block = '*/' not in line
                continue
            if not line or line.startswith('//') or line.startswith('import ') \
                    or line.startswith('export ') or line.startswith('part ') \
                    or line.startswith('library'):
                continue
            if _statement.search(line):
                n += 1
    return n


def lib_files(pkg_dir):
    out = []
    lib = os.path.join(pkg_dir, 'lib')
    for d, _, names in os.walk(lib):
        for n in names:
            if n.endswith('.dart') and not n.endswith('.g.dart'):
                out.append(os.path.relpath(os.path.join(d, n), pkg_dir))
    return sorted(out)


def pct(hit, found):
    return '-' if found == 0 else f'{100.0 * hit / found:.1f}%'


def main(argv):
    show_files = '--files' in argv
    argv = [a for a in argv if a != '--files']
    json_out = None
    if '--json' in argv:
        i = argv.index('--json')
        json_out = argv[i + 1]
        del argv[i:i + 2]
    rows = []
    for spec in argv:
        name, pkg_dir, lcov = spec.split('=', 2)
        files = parse_lcov(lcov, pkg_dir)
        unloaded = {}
        for rel in lib_files(pkg_dir):
            if rel not in files:
                est = estimate_lines(os.path.join(pkg_dir, rel))
                if est:
                    unloaded[rel] = est
        found = sum(f for f, _ in files.values())
        hit = sum(h for _, h in files.values())
        rows.append({
            'name': name,
            'has_report': os.path.exists(lcov),
            'found': found,
            'hit': hit,
            'files': {k: list(v) for k, v in sorted(files.items())},
            'unloaded': unloaded,
            'unloaded_lines': sum(unloaded.values()),
        })

    print('| Package | Lines hit / found | Coverage | Never-loaded files '
          '(est. lines) | Incl. unloaded (est.) |')
    print('|---|---:|---:|---:|---:|')
    tf = th = tu = 0
    for r in rows:
        if not r['has_report']:
            cov = 'no tests'
        else:
            cov = pct(r['hit'], r['found'])
        print(f"| {r['name']} | {r['hit']} / {r['found']} | {cov} | "
              f"{len(r['unloaded'])} ({r['unloaded_lines']}) | "
              f"{pct(r['hit'], r['found'] + r['unloaded_lines'])} |")
        tf += r['found']
        th += r['hit']
        tu += r['unloaded_lines']
    print(f'| **all** | {th} / {tf} | {pct(th, tf)} | ({tu}) | '
          f'{pct(th, tf + tu)} |')

    if show_files:
        for r in rows:
            print(f"\n### {r['name']}\n")
            if not r['files'] and not r['unloaded']:
                print('(no lib files)')
                continue
            print('| File | Hit / found | Coverage |')
            print('|---|---:|---:|')
            ordered = sorted(r['files'].items(),
                             key=lambda kv: (kv[1][1] / kv[1][0]
                                             if kv[1][0] else 1.0, kv[0]))
            for path, (found, hit) in ordered:
                print(f'| {path} | {hit} / {found} | {pct(hit, found)} |')
            for path, est in sorted(r['unloaded'].items()):
                print(f'| {path} | never loaded (~{est} lines) | 0% |')

    if json_out:
        with open(json_out, 'w') as f:
            json.dump(rows, f, indent=1)


if __name__ == '__main__':
    main(sys.argv[1:])
