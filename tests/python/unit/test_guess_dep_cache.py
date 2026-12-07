#!/usr/bin/env python3
"""Tests for guess-dep.py caching (port of tests/perl/unit/guess-dep-cache.t)."""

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


class TestGuessDepCache(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.examples = self.dir / 'examples.json'
        self.depdef = self.dir / 'dep.json'
        self.prompt = self.dir / 'prompt.md'
        self.infile = self.dir / 'in.csv'
        self.cachedb = self.dir / 'cache.db'
        self.reqlog = self.dir / 'req.log'

        self.examples.write_text(json.dumps([]), encoding='utf-8')
        self.depdef.write_text(json.dumps({
            'Engineering & Technology': 'software, data',
        }), encoding='utf-8')
        self.prompt.write_text('Classify the job.\n', encoding='utf-8')
        self.infile.write_text(','.join([
            'ats', 'Acme', '1', 'Backend Eng', '', 'Team',
            'ft', 'Berlin', 'false', 'onsite',
            '2026-11-01T00:00:00+00:00', 'u', '1',
        ]) + '\n', encoding='utf-8')
        self.reqlog.write_text('', encoding='utf-8')

    def tearDown(self):
        self.tmp.cleanup()

    def count_requests(self):
        # Use mock.requests count instead of file for simplicity
        return len(self.mock.requests) if self.mock else 0

    def run_script(self, model):
        errfile = self.dir / 'err.txt'
        if errfile.exists():
            errfile.unlink()
        with open(self.infile, 'r', encoding='utf-8') as inf:
            proc = subprocess.run(
                [sys.executable, str(SCRIPT),
                 '-db', str(self.cachedb),
                 '-url', self.url, '-m', model,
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

    def test_cache_behavior(self):
        with MockOllama([
            reply_content({'group': 'engineering-technology', 'reason': 'mock'}),
            reply_content({'group': 'engineering-technology', 'reason': 'mock'}),
        ]) as mock:
            self.mock = mock
            self.url = mock.url

            # Run 1: cache miss
            before = self.count_requests()
            rc1, out1, _ = self.run_script('mock:1')
            after = self.count_requests()
            self.assertEqual(rc1, 0)
            self.assertEqual(after - before, 1, 'run 1: LLM called once')
            self.assertTrue(self.cachedb.exists())
            self.assertIn('engineering-technology', out1)

            # Run 2: same model -> cache hit
            before = self.count_requests()
            rc2, out2, _ = self.run_script('mock:1')
            after = self.count_requests()
            self.assertEqual(rc2, 0)
            self.assertEqual(after - before, 0, 'run 2: cache hit')
            self.assertEqual(out2, out1, 'run 2: byte-identical output')

            # Run 3: different model -> new namespace -> miss
            before = self.count_requests()
            rc3, _, _ = self.run_script('mock:2')
            after = self.count_requests()
            self.assertEqual(rc3, 0)
            self.assertEqual(after - before, 1, 'run 3: new model cache miss')


if __name__ == '__main__':
    unittest.main()