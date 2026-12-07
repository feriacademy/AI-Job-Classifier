#!/usr/bin/env python3
"""Validate department group name or slug (port of src/perl/validate-dep.pl)."""

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))

from departments import load_departments, build_department_index  # noqa: E402
from csv_line import norm  # noqa: E402

USAGE = 'Usage: validate-dep.py -dep <departments.json> -g <group>\n'


def main(argv=None):
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument('-dep')
    parser.add_argument('-g')
    args, unknown = parser.parse_known_args(argv)

    if not args.dep or args.g is None:
        sys.stderr.write(USAGE)
        return 1

    try:
        departments = load_departments(args.dep)
    except Exception as exc:
        sys.stderr.write(f'Error loading departments: {exc}\n')
        return 1

    _, group_slugs, _ = build_department_index(departments)
    target_norm = norm(args.g)

    if target_norm in group_slugs or args.g in departments:
        return 0

    sys.stderr.write(f"error: --dep '{args.g}' (slug '{target_norm}') not found in {args.dep}\n")
    sys.stderr.write('available groups:\n')
    for g in sorted(departments.keys()):
        sys.stderr.write(f'  - {g}\n')
    return 1


if __name__ == '__main__':
    sys.exit(main())