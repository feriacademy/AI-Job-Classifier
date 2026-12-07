#!/usr/bin/env python3
"""Parse location strings in CSV via LocationSlugParser (port of src/perl/parse-location.pl)."""

import argparse
import json
import re
import sys
import unicodedata
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))

from csv_line import parse_line, write_line, norm  # noqa: E402
from location_slug_parser import LocationSlugParser  # noqa: E402

WORDS = [
    'remote', 'home-office', 'work-from-home', 'home-based', 'home',
    'office', 'onsite', 'on-site', 'hybrid', 'days', 'week',
]
RMRGX = '|'.join(re.escape(w) for w in WORDS)

REMOTE = ['remote', 'home-office', 'work-from-home', 'home-based']
RERGX = '|'.join(re.escape(w) for w in REMOTE)
ONSITE = ['onsite', 'office', 'on-site']
OSRGX = '|'.join(re.escape(w) for w in ONSITE)
HYBRID = ['hybrid']
HYRGX = '|'.join(re.escape(w) for w in HYBRID)


def parse_args(argv):
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument('-c', type=int)
    parser.add_argument('-f', type=str)
    args, _ = parser.parse_known_args(argv)
    return args.c, args.f


def rm_norm(line):
    if not line:
        return ''
    line = unicodedata.normalize('NFKD', str(line)).lower()
    line = re.sub(rf'\b(?:{RMRGX})\b', '', line, flags=re.IGNORECASE)
    line = re.sub(r'[^a-z]', ' ', line)
    line = re.sub(r'\s+', ' ', line).strip()
    return re.sub(r'\s+', '-', line)


def parse_location(parser, loc_string):
    result = parser.parse(rm_norm(loc_string))
    status = result.get('status')
    if status in ('partial', 'resolved'):
        loc_list = []
        for loc in result.get('locations', []):
            country = loc.get('country', '')
            state = loc.get('state')
            loc_list.append(f"{country}:{state}" if state else country)
        for equivocal in result.get('equivocals', []):
            for loc in equivocal:
                country = loc.get('country', '')
                state = loc.get('state')
                loc_list.append(f"{country}:{state}" if state else country)
        return '|'.join(loc_list)
    return ''


def parse_arrangement(location, is_wp_remote, wp_type):
    loc_norm = norm(location)
    wp_norm = norm(wp_type)
    is_rem_norm = norm(is_wp_remote)

    lst = {}
    if re.search(rf'\b(?:{RERGX})\b', loc_norm, re.IGNORECASE):
        lst['remote'] = 1
        loc_norm = re.sub(rf'\b(?:{RERGX})\b', '', loc_norm, flags=re.IGNORECASE)
    if re.search(rf'\b(?:{OSRGX})\b', loc_norm, re.IGNORECASE):
        lst['onsite'] = 1
        loc_norm = re.sub(rf'\b(?:{OSRGX})\b', '', loc_norm, flags=re.IGNORECASE)
    if re.search(rf'\b(?:{HYRGX})\b', loc_norm, re.IGNORECASE):
        lst['hybrid'] = 1
        loc_norm = re.sub(rf'\b(?:{HYRGX})\b', '', loc_norm, flags=re.IGNORECASE)

    if re.search(rf'\b(?:{RERGX})\b', wp_norm, re.IGNORECASE):
        lst['remote'] = 1
    if re.search(rf'\b(?:{OSRGX})\b', wp_norm, re.IGNORECASE):
        lst['onsite'] = 1
    if re.search(rf'\b(?:{HYRGX})\b', wp_norm, re.IGNORECASE):
        lst['hybrid'] = 1

    if re.search(r'\bfalse\b', is_rem_norm, re.IGNORECASE):
        lst['onsite'] = 1

    if len(lst) > 1:
        return 'mixed'
    return '|'.join(sorted(lst.keys()))


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    col, file = parse_args(argv)
    if col is None or file is None:
        sys.stderr.write(
            'Usage: parse-location.py -f <geo location json file> -c <col>\n')
        return 1

    col -= 1  # 1-based to 0-based
    geo_data = json.loads(Path(file).read_text(encoding='utf-8'))
    parser = LocationSlugParser(data=geo_data)

    sys.stdin.reconfigure(encoding='utf-8')  # type: ignore
    sys.stdout.reconfigure(encoding='utf-8')  # type: ignore

    for line in sys.stdin:
        clean = line.rstrip('\r\n')
        if not clean:
            continue
        try:
            row = parse_line(clean)
            loc_str = row[col] if col < len(row) else ''
            is_rem = row[col + 1] if col + 1 < len(row) else ''
            wp_t = row[col + 2] if col + 2 < len(row) else ''

            location = parse_location(parser, loc_str)
            arrangement = parse_arrangement(loc_str, is_rem, wp_t)
            sys.stdout.write(write_line(row + [location, arrangement]))
            sys.stdout.flush()
        except Exception as exc:
            sys.stderr.write(f'Error processing line: {exc}\n')
            sys.stdout.write(line)
    return 0


if __name__ == '__main__':
    sys.exit(main())
