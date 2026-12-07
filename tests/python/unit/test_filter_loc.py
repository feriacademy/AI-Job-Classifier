#!/usr/bin/env python3
"""Tests for filter-loc.py (port of tests/perl/unit/filter-loc.t)."""

import subprocess
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'filter-loc.py'


def run_filter_loc(content, args):
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        input=content,
        capture_output=True,
        text=True,
        cwd=str(REPO_ROOT),
    )
    return proc.returncode, proc.stdout, proc.stderr


def make_row(row_id, location):
    return ','.join([
        'ats', 'Co', row_id, 'Title', 'Eng', 'Team', 'ft',
        location, 'false', 'onsite', '2026-11-01T00:00:00+00:00', 'u', '1',
    ])


class TestFilterLoc(unittest.TestCase):
    def setUp(self):
        self.rows = [
            ('1', 'Germany'),
            ('2', 'Remote'),
            ('3', ''),
            ('4', 'United States'),
            ('5', 'germany'),
        ]
        self.content = '\n'.join(make_row(rid, loc) for rid, loc in self.rows) + '\n'

    def test_filter_loc_matches(self):
        rc, out, err = run_filter_loc(self.content, ['-c', '8', '-m', 'germany|remote'])
        self.assertEqual(rc, 0, f'stderr: {err}')
        lines = [l for l in out.split('\n') if l.strip()]
        self.assertEqual(len(lines), 4)
        ids = [l.split(',')[2] for l in lines]
        self.assertEqual(ids, ['1', '2', '3', '5'])

    def test_filter_loc_multi_word(self):
        rc, out, err = run_filter_loc(self.content, ['-c', '8', '-m', 'united-states'])
        self.assertEqual(rc, 0, f'stderr: {err}')
        lines = [l for l in out.split('\n') if l.strip()]
        ids = [l.split(',')[2] for l in lines]
        self.assertEqual(ids, ['3', '4'])


if __name__ == '__main__':
    unittest.main()