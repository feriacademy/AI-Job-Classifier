#!/usr/bin/env python3
"""Tests for filter-time.py CLI (port of tests/perl/unit/filter-time.t)."""

import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'filter-time.py'


def run_filter_time(content, args):
    """Run filter-time.py with content on stdin; return (rc, stdout, stderr)."""
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        input=content,
        capture_output=True,
        text=True,
        cwd=str(REPO_ROOT),
    )
    return proc.returncode, proc.stdout, proc.stderr


def make_row(row_id, timestamp):
    return ','.join([
        'ats', 'Co', row_id, 'Title', 'Eng', 'Team', 'ft',
        'Berlin', 'false', 'onsite', timestamp, 'http://x', '1',
    ])


class TestFilterTime(unittest.TestCase):
    def setUp(self):
        now = datetime.now(timezone.utc)
        recent = (now - timedelta(days=10)).strftime('%Y-%m-%dT%H:%M:%S+00:00')
        old = (now - timedelta(days=400)).strftime('%Y-%m-%dT%H:%M:%S+00:00')
        self.content = '\n'.join([
            make_row('1', recent),   # keep
            make_row('2', old),      # drop
            make_row('3', recent),   # keep
        ]) + '\n'

    def test_keeps_recent_rows_only(self):
        rc, out, err = run_filter_time(self.content, ['-c', '11', '-d', '180'])
        self.assertEqual(rc, 0, f'stderr: {err}')
        lines = [line for line in out.split('\n') if line.strip()]
        self.assertEqual(len(lines), 2)
        self.assertTrue(lines[0].startswith('ats,Co,1,'))
        self.assertTrue(lines[1].startswith('ats,Co,3,'))
        self.assertNotIn('ats,Co,2,', out)


if __name__ == '__main__':
    unittest.main()