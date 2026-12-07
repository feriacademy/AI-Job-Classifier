#!/usr/bin/env python3
"""Tests for guess-dep.py (port of tests/perl/unit/guess-dep.t)."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / 'src' / 'python' / 'guess-dep.py'

# Import mock server from sibling
sys.path.insert(0, str(Path(__file__).resolve().parent))
from mock_ollama import MockOllama, reply_content  # noqa: E402


class TestGuessDep(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.examples = self.dir / 'examples.json'
        self.depdef = self.dir / 'dep.json'
        self.prompt = self.dir / 'prompt.md'
        self.infile = self.dir / 'in.csv'

        self.examples.write_text(json.dumps([
            {'title': 'X', 'department': '', 'team': '',
             'reason': 'r', 'group': 'unclassified'},
        ]), encoding='utf-8')
        self.depdef.write_text(json.dumps({
            'Engineering & Technology': 'software, data, platform',
            'Sales': 'revenue',
        }), encoding='utf-8')
        self.prompt.write_text('Classify the job.\n', encoding='utf-8')

        row = ','.join([
            'ats', 'Acme', '42', 'Senior Backend Engineer', '', 'Backend',
            'ft', 'Berlin', 'false', 'onsite', '2026-11-01T00:00:00+00:00',
            'http://x', '1',
        ])
        self.infile.write_text(row + '\n', encoding='utf-8')

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, url, model='mock'):
        errfile = self.dir / 'err.txt'
        with open(self.infile, 'r', encoding='utf-8') as inf:
            proc = subprocess.run(
                [sys.executable, str(SCRIPT),
                 '-url', url, '-m', model,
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

    def test_basic_classification(self):
        with MockOllama([
            reply_content({'group': 'engineering-technology',
                           'reason': 'title mentions backend engineering'}),
        ]) as mock:
            rc, out, err = self.run_script(mock.url)
        self.assertEqual(rc, 0, f'stderr: {err}')
        lines = [l for l in out.split('\n') if l.strip()]
        self.assertEqual(len(lines), 1, 'one output row')

        import csv, io
        csv_reader = csv.reader(io.StringIO(lines[0]))
        fields = next(csv_reader)
        self.assertEqual(len(fields), 15, '13 input + group + reason')
        self.assertEqual(fields[13], 'engineering-technology')
        self.assertEqual(fields[14], 'title mentions backend engineering')

        # Verify request content
        self.assertTrue(mock.requests, 'mock received request')
        sent = json.loads(mock.requests[0].decode('utf-8'))
        last_user = sent['messages'][-1]['content']
        self.assertIn('Title: Senior Backend Engineer', last_user)
        self.assertIn('Department: ', last_user)
        self.assertIn('Team: Backend', last_user)


if __name__ == '__main__':
    unittest.main()