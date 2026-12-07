#!/usr/bin/env python3
"""Tests for parse-location.py."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'parse-location.py'


class TestParseLocationScript(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.geofile = self.dir / 'geo.json'
        self.infile = self.dir / 'in.csv'

        self.geofile.write_text(json.dumps({
            'germany': {
                'slugs': ['germany'],
                'berlin': {'slugs': ['berlin']},
            },
        }), encoding='utf-8')

        # col 8 (1-based) -> index 7
        row = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'Berlin, Germany', 'false', 'onsite']
        self.infile.write_text(','.join(row) + '\n', encoding='utf-8')

    def tearDown(self):
        self.tmp.cleanup()

    def test_parse_location_script(self):
        with open(self.infile, 'r', encoding='utf-8') as inf:
            proc = subprocess.run(
                [sys.executable, str(SCRIPT), '-f', str(self.geofile), '-c', '8'],
                stdin=inf,
                capture_output=True,
                text=True,
                cwd=str(REPO_ROOT),
            )
        self.assertEqual(proc.returncode, 0, f'stderr: {proc.stderr}')
        self.assertIn('germany:berlin', proc.stdout)
        self.assertIn('onsite', proc.stdout)


if __name__ == '__main__':
    unittest.main()