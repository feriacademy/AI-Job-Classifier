#!/usr/bin/env python3
"""Tests for guess-wp.py (port of tests/perl/unit/guess-wp.t)."""

import csv
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'guess-wp.py'

sys.path.insert(0, str(Path(__file__).resolve().parent))
from mock_ollama import MockOllama, reply_content  # noqa: E402


class TestGuessWp(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.examples = self.dir / 'examples.json'
        self.workplace = self.dir / 'workplace.json'
        self.prompt = self.dir / 'prompt.md'
        self.infile = self.dir / 'in.csv'
        self.cachedb = self.dir / 'cache.db'

        self.examples.write_text(json.dumps([]), encoding='utf-8')
        self.prompt.write_text(
            'Determine where applicants must be located.\n', encoding='utf-8')
        self.workplace.write_text(json.dumps({
            'arrangements': ['remote', 'hybrid', 'onsite', 'unknown'],
            'scopes': {
                'worldwide': {'description': 'open anywhere'},
                'region': {'description': 'limited to a region'},
                'countries': {'description': 'specific countries'},
                'unknown': {'description': 'not enough info'},
            },
            'regions': {'Global': 'x', 'EMEA': 'x', 'Europe': 'x', 'EU': 'x',
                        'DACH': 'x', 'APAC': 'x', 'AMER': 'x'},
            'countries': {
                'DE': {'name': 'Germany', 'aliases': []},
                'US': {'name': 'United States', 'aliases': []},
                'FR': {'name': 'France', 'aliases': []},
            },
        }), encoding='utf-8')
        self.infile.write_text('Backend Eng,Berlin,true,Remote\n', encoding='utf-8')

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, url, model):
        errfile = self.dir / 'err.txt'
        if errfile.exists():
            errfile.unlink()
        with open(self.infile, 'r', encoding='utf-8') as inf:
            proc = subprocess.run(
                [sys.executable, str(SCRIPT),
                 '-db', str(self.cachedb), '-url', url, '-m', model,
                 '-e', str(self.examples), '-w', str(self.workplace),
                 '-p', str(self.prompt),
                 '-tc', '1', '-lc', '2', '-rc', '3', '-wc', '4'],
                stdin=inf,
                capture_output=True,
                text=True,
                cwd=str(REPO_ROOT),
            )
        errfile.write_text(proc.stderr, encoding='utf-8')
        return proc.returncode, proc.stdout, proc.stderr

    def test_classification_and_cache(self):
        with MockOllama([
            reply_content({
                'arrangement': 'remote', 'scope': 'countries',
                'countries': ['DE'], 'regions': [],
                'reason': 'Germany listed',
            }),
            reply_content({
                'arrangement': 'remote', 'scope': 'countries',
                'countries': ['XX', 'DE'], 'regions': [],
                'reason': 'DE + junk',
            }),
        ]) as mock:
            self.mock = mock

            # Run 1: cache miss, valid DE output
            rc1, out1, err1 = self.run_script(mock.url, 'mock:1')
            self.assertEqual(rc1, 0, f'stderr: {err1}')
            lines1 = [l for l in out1.split('\n') if l.strip()]
            self.assertEqual(len(lines1), 1, 'run 1: one output row')
            fields = next(csv.reader(io.StringIO(lines1[0])))
            self.assertEqual(len(fields), 9, 'run 1: 9 cols (4 input + 5)')
            self.assertEqual(fields[4], 'remote', 'run 1: arrangement')
            self.assertEqual(fields[5], 'countries', 'run 1: scope')
            self.assertEqual(fields[6], 'DE', 'run 1: countries')
            self.assertEqual(fields[7], '', 'run 1: regions empty')
            self.assertEqual(fields[8], 'Germany listed', 'run 1: reason')

            # Run 2: cache hit, model not called
            rc2, out2, _ = self.run_script(mock.url, 'mock:1')
            self.assertEqual(rc2, 0)
            self.assertEqual(out2, out1, 'run 2: byte-identical (cache hit)')

            # Run 3: invalid ISO XX filtered out
            rc3, out3, err3 = self.run_script(mock.url, 'mock:2')
            self.assertEqual(rc3, 0, f'stderr: {err3}')
            lines3 = [l for l in out3.split('\n') if l.strip()]
            fields3 = next(csv.reader(io.StringIO(lines3[0])))
            self.assertEqual(fields3[6], 'DE', 'run 3: XX filtered out')

        # Exactly 2 requests: run 1 (miss) + run 3 (new model miss)
        self.assertEqual(len(mock.requests), 2, 'exactly two LLM calls')


if __name__ == '__main__':
    unittest.main()