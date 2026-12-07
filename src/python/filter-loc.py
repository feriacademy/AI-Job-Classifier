#!/usr/bin/env python3
"""Filter rows by location regex match (port of src/perl/filter-loc.pl)."""

import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))

from csv_line import parse_line, norm  # noqa: E402

USAGE = 'Usage: filter-loc.py -m <regex> -c <col>\n'


def parse_args(argv):
    match_regex = None
    col = None
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == '-m' and i + 1 < len(argv):
            match_regex = argv[i + 1]
            i += 2
        elif arg == '-c' and i + 1 < len(argv):
            col = argv[i + 1]
            i += 2
        else:
            i += 1
    return match_regex, col


def process_line(line, col, pattern):
    clean = line.rstrip('\r\n')
    try:
        row = parse_line(clean)
    except Exception as exc:
        raise ValueError(f'Invalid CSV: {clean}') from exc

    val = row[col] if col < len(row) else ''
    s = norm(val)

    if s == '' or pattern.search(s):
        return clean + '\n'
    return None


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    match_regex, col = parse_args(argv)
    if match_regex is None or col is None:
        sys.stderr.write(USAGE)
        return 1

    try:
        col_idx = int(col) - 1
        pattern = re.compile(match_regex, re.I | re.ASCII)
    except Exception:
        sys.stderr.write(USAGE)
        return 1

    sys.stdin.reconfigure(encoding='utf-8')  # type: ignore
    sys.stdout.reconfigure(encoding='utf-8')  # type: ignore

    for line in sys.stdin:
        try:
            output = process_line(line, col_idx, pattern)
            if output is not None:
                sys.stdout.write(output)
        except Exception as exc:
            sys.stderr.write(f'Error processing line: {exc}\n')
            sys.stdout.write(line)
    sys.stdout.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main())