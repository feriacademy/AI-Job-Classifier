#!/usr/bin/env python3
"""Tests for filter-dep.py (port of tests/perl/unit/filter-dep.t)."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'filter-dep.py'


class TestFilterDep(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dep_file = Path(self.tmp.name) / 'dep.json'
        self.dep_file.write_text(json.dumps({
            'Engineering & Technology': ['Engineering', 'Backend'],
            'Sales, GTM & Partnerships': ['Sales'],
        }), encoding='utf-8')

        rows = [
            ('1', 'Engineering'),
            ('2', 'backend'),
            ('3', 'Sales'),
            ('4', 'Mystery'),
            ('5', ''),
            ('6', 'engineering-technology'),
            ('7', 'sales-gtm-partnerships'),
            ('8', 'mystery-slug'),
        ]
        in_data = '\n'.join(
            f'ats,Co,{rid},Title,{dep}' for rid, dep in rows
        ) + '\n'
        self.infile = Path(self.tmp.name) / 'in.csv'
        self.infile.write_text(in_data, encoding='utf-8')

    def tearDown(self):
        self.tmp.cleanup()

    def run_filter(self, group):
        errfile = Path(self.tmp.name) / 'err.txt'
        with open(self.infile, 'r', encoding='utf-8') as inf:
            proc = subprocess.run(
                [sys.executable, str(SCRIPT), '-dep', str(self.dep_file), '-g', group, '-c', '5'],
                stdin=inf,
                capture_output=True,
                text=True,
                cwd=str(REPO_ROOT),
            )
        return proc.returncode, [
            line.split(',')[2] for line in proc.stdout.split('\n') if line.strip()
        ]

    def test_filter_group_mode(self):
        rc, ids = self.run_filter('Engineering & Technology')
        self.assertEqual(rc, 0)
        self.assertEqual(ids, ['1', '2', '6'])

    def test_filter_empty_group_mode(self):
        rc, ids = self.run_filter('')
        self.assertEqual(rc, 0)
        self.assertEqual(ids, ['4', '5', '8'])


if __name__ == '__main__':
    unittest.main()