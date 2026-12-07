#!/usr/bin/env python3
"""Tests for guess-dep.py error handling (port of tests/perl/unit/guess-dep-errors.t)."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'guess-dep.py'

sys.path.insert(0, str(Path(__file__).resolve().parent))
from mock_ollama import MockOllama, reply_content  # noqa: E402


class TestGuessDepErrors(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.examples = self.dir / 'examples.json'
        self.depdef = self.dir / 'dep.json'
        self.prompt = self.dir / 'prompt.md'
        self.infile = self.dir / 'in.csv'

        self.examples.write_text(json.dumps([]), encoding='utf-8')
        self.depdef.write_text(json.dumps({
            'Engineering & Technology': 'software, data, platform',
        }), encoding='utf-8')
        self.prompt.write_text('Classify the job.\n', encoding='utf-8')

        self.original_row = ','.join([
            'ats', 'Acme', '42', 'Senior Backend Engineer', '', 'Backend',
            'ft', 'Berlin', 'false', 'onsite', '2026-11-01T00:00:00+00:00',
            'http://x', '1',
        ])
        self.infile.write_text(self.original_row + '\n', encoding='utf-8')

    def tearDown(self):
        self.tmp.cleanup()

    def run_one(self, status_code, body):
        """Run script against mock returning (status, body)."""
        with MockOllama([(status_code, body)]) as mock:
            errfile = self.dir / 'err.txt'
            with open(self.infile, 'r', encoding='utf-8') as inf:
                proc = subprocess.run(
                    [sys.executable, str(SCRIPT),
                     '-url', mock.url, '-m', 'mock',
                     '-e', str(self.examples), '-d', str(self.depdef),
                     '-p', str(self.prompt),
                     '-tc', '4', '-dc', '5', '-rc', '6'],
                    stdin=inf,
                    capture_output=True,
                    text=True,
                    cwd=str(REPO_ROOT),
                )
            errfile.write_text(proc.stderr, encoding='utf-8')
            return proc.returncode, proc.stdout, proc.stderr

    def test_error_cases(self):
        cases = [
            ('non-200 response', 500, 'internal error',
             'Ollama request failed'),
            ('ollama root not hash', 200, '[1,2,3]',
             'Ollama result is not a hash'),
            ('no message.content', 200, '{}',
             'Ollama returned no message content'),
            ('content not JSON', 200,
             json.dumps({'message': {'content': 'not json'}}),
             'Result JSON decode error'),
            ('result not a hash', 200,
             json.dumps({'message': {'content': json.dumps([1,2])}}),
             'Result is not a hash'),
            ('unknown group', 200,
             json.dumps({'message': {'content': json.dumps({
                 'group': 'nonsense', 'reason': 'x'
             })}}),
             'unknown group'),
            ('empty reason', 200,
             json.dumps({'message': {'content': json.dumps({
                 'group': 'engineering-technology', 'reason': ''
             })}}),
             'empty reason'),
        ]

        for name, code, body, err_substr in cases:
            with self.subTest(name=name):
                rc, out, err = self.run_one(code, body)
                self.assertEqual(rc, 0, f'{name}: batch continues (rc=0)')
                self.assertIn(err_substr, err, f'{name}: stderr matches')
                lines = [l for l in out.split('\n') if l.strip()]
                self.assertEqual(len(lines), 1, f'{name}: one row emitted')
                self.assertEqual(lines[0], self.original_row,
                                 f'{name}: row passed through unchanged')


if __name__ == '__main__':
    unittest.main()