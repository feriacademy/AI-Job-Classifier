#!/usr/bin/env python3
"""Tests for malformed input handling across filters (port of tests/perl/unit/malformed-input.t)."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]


class TestMalformedInput(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.infile = self.dir / 'in.csv'
        self.errfile = self.dir / 'err.txt'

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, script_rel, args, content):
        self.infile.write_text(content, encoding='utf-8')
        script = REPO_ROOT / script_rel
        with open(self.infile, 'r', encoding='utf-8') as inf:
            proc = subprocess.run(
                [sys.executable, str(script), *args],
                stdin=inf,
                capture_output=True,
                text=True,
                cwd=str(REPO_ROOT),
            )
        return proc.returncode, proc.stdout, proc.stderr

    def test_filter_time_invalid_date(self):
        line = 'a,b,c,d,e,f,g,h,i,j,not-a-date,l,m\n'
        rc, out, err = self.run_script('src/python/filter-time.py', ['-c', '11', '-d', '180'], line)
        self.assertEqual(rc, 0)
        self.assertEqual(out, line)
        self.assertIn('Error processing line', err)

    def test_filter_loc_invalid_csv(self):
        line = 'a,b,c,d,e,f,g,"unclosed,false,onsite,x,y,z\n'
        rc, out, err = self.run_script('src/python/filter-loc.py', ['-c', '8', '-m', 'germany'], line)
        self.assertEqual(rc, 0)
        self.assertEqual(out, line)
        self.assertIn('Error processing line', err)

    def test_filter_dep_invalid_csv(self):
        depfile = self.dir / 'dep.json'
        depfile.write_text(json.dumps({'Engineering & Technology': ['Engineering']}), encoding='utf-8')
        line = 'a,b,c,d,"unclosed,e,f,g\n'
        rc, out, err = self.run_script(
            'src/python/filter-dep.py',
            ['-dep', str(depfile), '-g', 'Engineering & Technology', '-c', '5'],
            line,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(out, line)
        self.assertIn('Error processing line', err)


if __name__ == '__main__':
    unittest.main()