#!/usr/bin/env python3
"""Tests for validate-dep.py (port of tests/perl/unit/validate-dep.t)."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'validate-dep.py'


class TestValidateDep(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dep_file = Path(self.tmp.name) / 'dep.json'
        self.dep_file.write_text(json.dumps({
            'Engineering & Technology': ['Engineering'],
            'Sales': ['Sales'],
        }), encoding='utf-8')

    def tearDown(self):
        self.tmp.cleanup()

    def run_validate(self, group):
        proc = subprocess.run(
            [sys.executable, str(SCRIPT), '-dep', str(self.dep_file), '-g', group],
            capture_output=True,
            text=True,
            cwd=str(REPO_ROOT),
        )
        return proc.returncode, proc.stdout, proc.stderr

    def test_display_name_valid(self):
        rc, _, _ = self.run_validate('Engineering & Technology')
        self.assertEqual(rc, 0)

    def test_slug_valid(self):
        rc, _, _ = self.run_validate('engineering-technology')
        self.assertEqual(rc, 0)

    def test_member_name_alone_invalid(self):
        rc, _, _ = self.run_validate('Engineering')
        self.assertEqual(rc, 1)

    def test_unknown_invalid_lists_groups(self):
        rc, _, err = self.run_validate('Nonsense')
        self.assertEqual(rc, 1)
        self.assertIn('available groups:', err)


if __name__ == '__main__':
    unittest.main()