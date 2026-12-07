#!/usr/bin/env python3
"""Filter rows by department group membership or unknowns (port of src/perl/filter-dep.pl)."""

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))

from csv_line import parse_line, write_line, norm  # noqa: E402
from departments import load_departments, build_department_index  # noqa: E402

USAGE = 'Usage: filter-dep.py -dep <departments.json> -g <group> -c <col>\n'


def process_line(line, col_idx, group_name, departments, group_map, group_slugs):
    clean = line.rstrip('\r\n')
    try:
        row = parse_line(clean)
    except Exception as exc:
        raise ValueError(f'Invalid CSV: {clean}') from exc

    val = row[col_idx] if col_idx < len(row) else ''
    val_norm = norm(val)

    if group_name == '':
        # Keep rows NOT in any known group (unknowns / empty)
        is_known = val_norm in group_slugs or val_norm in group_map or any(
            val_norm == norm(m) for members in departments.values() for m in members
        )
        if not is_known:
            return clean + '\n'
    else:
        # Keep rows in target group
        target_slug = norm(group_name)
        matched = False
        if val_norm == target_slug:
            matched = True
        elif val_norm in group_map and group_map[val_norm] == group_name:
            matched = True
        else:
            # Check if val matches any member of group_name
            members = departments.get(group_name, [])
            if any(val_norm == norm(m) for m in members):
                matched = True

        if matched:
            return clean + '\n'

    return None


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument('-dep')
    parser.add_argument('-g')
    parser.add_argument('-c')
    args, _ = parser.parse_known_args(argv)

    if not args.dep or args.g is None or not args.c:
        sys.stderr.write(USAGE)
        return 1

    try:
        departments = load_departments(args.dep)
        group_map, group_slugs, _ = build_department_index(departments)
        col_idx = int(args.c) - 1
    except Exception:
        sys.stderr.write(USAGE)
        return 1

    sys.stdin.reconfigure(encoding='utf-8')  # type: ignore
    sys.stdout.reconfigure(encoding='utf-8')  # type: ignore

    for line in sys.stdin:
        try:
            output = process_line(
                line, col_idx, args.g, departments, group_map, group_slugs
            )
            if output is not None:
                sys.stdout.write(output)
        except Exception as exc:
            sys.stderr.write(f'Error processing line: {exc}\n')
            sys.stdout.write(line)
    sys.stdout.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main())