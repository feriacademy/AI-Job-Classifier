#!/usr/bin/env python3
"""Unit tests for Cache module (port of tests/perl/unit/cache.t)."""

import tempfile
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'src' / 'python' / 'lib'))

from cache import Cache


class TestCache(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db_path = str(Path(self.tmp.name) / 'cache.db')
        self.base = {
            'model': 'test-model:1.0',
            'prompt_path': '/data/p.md',
            'prompt_hash': 'ph',
            'examples_path': '/data/e.json',
            'examples_hash': 'eh',
        }

    def tearDown(self):
        self.tmp.cleanup()

    def test_disabled_cache(self):
        c = Cache(kind='dep', nkeys=3, nvals=2)
        self.assertIsNone(c.get('a', 'b', 'c'))
        # Set doesn't die (silently ignores)
        try:
            c.set('a', 'b', 'c', 'v1', 'v2')
        except Exception as e:
            self.fail(f'disabled set raised: {e}')

    def test_roundtrip_3key_2val(self):
        c = Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base)
        c.set('T', 'D', 'M', 'grp', 'reason')
        self.assertEqual(c.get('T', 'D', 'M'), ['grp', 'reason'])

    def test_roundtrip_4key_5val(self):
        c = Cache(kind='loc', nkeys=4, nvals=5, path=self.db_path, **self.base)
        c.set('T', 'L', 'true', 'Remote', 'remote', 'countries', 'DE,FR', '', 'reason')
        self.assertEqual(
            c.get('T', 'L', 'true', 'Remote'),
            ['remote', 'countries', 'DE,FR', '', 'reason']
        )

    def test_persistence(self):
        Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base).set('T', 'D', 'M', 'g', 'r')
        c = Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base)
        self.assertEqual(c.get('T', 'D', 'M'), ['g', 'r'])

    def test_normalization(self):
        c = Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base)
        c.set('Backend  Eng', 'ENG', 'Team', 'g', 'r')
        self.assertEqual(c.get('backend eng', 'eng', 'team'), ['g', 'r'])

    def test_namespace_isolation(self):
        a = Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base)
        a.set('T', 'D', 'M', 'g', 'r')
        b_kwargs = {**self.base, 'model': 'other:2.0'}
        b = Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **b_kwargs)
        self.assertNotEqual(a.namespace(), b.namespace())
        self.assertIsNone(b.get('T', 'D', 'M'))

    def test_kind_separation(self):
        dep = Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base)
        loc = Cache(kind='loc', nkeys=4, nvals=5, path=self.db_path, **self.base)
        dep.set('a', 'b', 'c', 'dep-val', 'x')
        loc.set('a', 'b', 'c', 'd', 'loc-v1', 'loc-v2', 'loc-v3', 'loc-v4', 'loc-v5')
        self.assertEqual(dep.get('a', 'b', 'c'), ['dep-val', 'x'])
        self.assertEqual(
            loc.get('a', 'b', 'c', 'd'),
            ['loc-v1', 'loc-v2', 'loc-v3', 'loc-v4', 'loc-v5']
        )

    def test_arity_validation(self):
        c = Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base)
        with self.assertRaisesRegex(ValueError, r'expected 3 keys, got 2'):
            c.get('a', 'b')
        with self.assertRaisesRegex(ValueError, r'expected 5 args, got 4'):
            c.set('a', 'b', 'c', 'v1')

    def test_sticky_kind_arity(self):
        Cache(kind='dep', nkeys=3, nvals=2, path=self.db_path, **self.base)
        with self.assertRaisesRegex(ValueError, r'registered as \(3,2\) but got \(4,5\)'):
            Cache(kind='dep', nkeys=4, nvals=5, path=self.db_path, **self.base)


if __name__ == '__main__':
    unittest.main()