#!/usr/bin/env python3
"""Tests for filter-time.py header handling (port of tests/perl/unit/header.t)."""

import subprocess
import sys
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'filter-time.py'

HEADER = ('ats,company,id,title,department,team,employmentType,location,'
          'isRemote,workplaceType,publishedAt,jobUrl,matched\n')


def run_with(content, args):
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        input=content,
        capture_output=True,
        text=True,
        cwd=str(REPO_ROOT),
    )
    return proc.returncode, proc.stdout, proc.stderr


class TestHeader(unittest.TestCase):
    def setUp(self):
        stamp = (datetime.now(timezone.utc) - timedelta(days=10)).strftime(
            '%Y-%m-%dT%H:%M:%S+00:00')
        self.data = f'ats,Acme,1,Eng,Engineering,Backend,ft,Berlin,false,onsite,{stamp},http://x,1\n'

    def test_header_with_h_drops_header_keeps_data(self):
        rc, out, err = run_with(HEADER + self.data, ['-c', '11', '-d', '180', '-h'])
        self.assertEqual(rc, 0, f'stderr: {err}')
        lines = [line for line in out.split('\n') if line.strip()]
        self.assertEqual(len(lines), 1)
        self.assertTrue(lines[0].startswith('ats,Acme,1,'))

    def test_header_without_h_passes_through(self):
        rc, out, err = run_with(HEADER + self.data, ['-c', '11', '-d', '180'])
        self.assertEqual(rc, 0, f'stderr: {err}')
        self.assertTrue(out.startswith('ats,company,id'), 'header passes through unchanged')
        lines = [line for line in out.split('\n') if line.strip()]
        self.assertEqual(len(lines), 2)

    def test_no_header_no_h_keeps_first_data_row(self):
        rc, out, err = run_with(self.data, ['-c', '11', '-d', '180'])
        self.assertEqual(rc, 0, f'stderr: {err}')
        lines = [line for line in out.split('\n') if line.strip()]
        self.assertEqual(len(lines), 1)
        self.assertTrue(lines[0].startswith('ats,Acme,1,'))


if __name__ == '__main__':
    unittest.main()