#!/usr/bin/env python3
"""Filter rows by publication recency (port of src/perl/filter-time.pl)."""

import os
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))

from csv_line import parse_line  # noqa: E402

USAGE = 'Usage: filter-time.py -c <col> -d <days> [-h]\n'


def parse_args(argv):
    """Parse Perl-style flags: -c COL -d DAYS -h (order-independent)."""
    days = None
    col = None
    skip_header = False
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == '-d' and i + 1 < len(argv):
            days = argv[i + 1]
            i += 2
        elif arg == '-c' and i + 1 < len(argv):
            col = argv[i + 1]
            i += 2
        elif arg == '-h':
            skip_header = True
            i += 1
        else:
            i += 1
    return days, col, skip_header


def parse_datetime(value):
    """Parse ISO8601; naive timestamps are treated as UTC."""
    text = value.strip()
    if text.endswith('Z'):
        text = text[:-1] + '+00:00'
    parsed = datetime.fromisoformat(text)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def process_line(line, col, cutoff):
    """Return the line (with trailing newline) if recent, else None."""
    clean = line.rstrip('\r\n')
    try:
        row = parse_line(clean)
    except Exception as exc:
        raise ValueError(f'Invalid CSV: {clean}') from exc

    value = row[col] if col < len(row) else ''
    published = parse_datetime(value)
    if published > cutoff:
        return clean + '\n'
    return None


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    days, col, skip_header = parse_args(argv)
    if col is None or days is None:
        sys.stderr.write(USAGE)
        return 1

    try:
        cutoff = datetime.now(timezone.utc) - timedelta(days=int(days))
    except ValueError:
        sys.stderr.write(USAGE)
        return 1

    col = int(col) - 1  # CLI is 1-based
    sys.stdin.reconfigure(encoding='utf-8')  # type: ignore
    sys.stdout.reconfigure(encoding='utf-8')  # type: ignore

    first = True
    for line in sys.stdin:
        if first:
            first = False
            if skip_header:
                continue
        try:
            output = process_line(line, col, cutoff)
            if output is not None:
                sys.stdout.write(output)
        except Exception as exc:
            sys.stderr.write(f'Error processing line: {exc}\n')
            sys.stdout.write(line)
    sys.stdout.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main())