#!/usr/bin/env python3
"""Unit tests for DepCache module (port of tests/perl/unit/depcache.t)."""

import hashlib
import tempfile
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'src' / 'python' / 'lib'))

from cache import DepCache


def sha1_hex(text: str) -> str:
    return hashlib.sha1(text.encode('utf-8')).hexdigest()


H_PROMPT_A = sha1_hex('prompt A bytes')
H_PROMPT_B = sha1_hex('prompt B bytes')
H_EX_A = sha1_hex('[]')
H_EX_B = sha1_hex('[{}]')


class TestDepCache(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db_path = str(Path(self.tmp.name) / 'cache.db')

    def tearDown(self):
        self.tmp.cleanup()

    def mk(self, db, **o):
        return DepCache(
            path=db,
            model=o.get('model', 'test-model:1.0'),
            prompt_path=o.get('prompt_path', '/data/prompt.md'),
            prompt_hash=o.get('prompt_hash', H_PROMPT_A),
            examples_path=o.get('examples_path', '/data/examples.json'),
            examples_hash=o.get('examples_hash', H_EX_A),
        )

    def test_empty_cache(self):
        self.assertIsNone(self.mk(self.db_path).get('T', 'D', 'R'))

    def test_roundtrip_and_persistence(self):
        db = self.db_path
        self.mk(db).set('Backend Eng', 'Eng', 'Team', 'engineering-technology', 'mock reason')
        self.assertEqual(
            self.mk(db).get('Backend Eng', 'Eng', 'Team'),
            ['engineering-technology', 'mock reason']
        )
        self.assertEqual(
            self.mk(db).get('backend  eng', 'ENG', 'team'),
            ['engineering-technology', 'mock reason']
        )

    def test_different_model_namespace(self):
        db = self.db_path
        a = self.mk(db)
        a.set('T', 'D', 'R', 'grp', 'reason')
        b = self.mk(db, model='other-model:2.0')
        self.assertNotEqual(a.namespace(), b.namespace())
        self.assertIsNone(b.get('T', 'D', 'R'))

    def test_different_prompt_namespace(self):
        db = self.db_path
        a = self.mk(db)
        a.set('T', 'D', 'R', 'grp', 'reason')
        b = self.mk(db, prompt_hash=H_PROMPT_B)
        self.assertNotEqual(a.namespace(), b.namespace())
        self.assertIsNone(b.get('T', 'D', 'R'))

    def test_same_content_different_paths(self):
        db = self.db_path
        a = self.mk(db, prompt_path='/a/prompt.md')
        b = self.mk(db, prompt_path='/b/prompt.md')
        self.assertEqual(a.namespace(), b.namespace())

    def test_required_validation(self):
        db = self.db_path
        with self.assertRaisesRegex(ValueError, r'model required'):
            DepCache(
                path=db, model='', prompt_path='/p', prompt_hash='x',
                examples_path='/e', examples_hash='x'
            )
        with self.assertRaisesRegex(ValueError, r'prompt_hash required'):
            DepCache(
                path=db, model='m', prompt_path='/p', prompt_hash='',
                examples_path='/e', examples_hash='x'
            )
        self.assertFalse(Path(db).exists())


if __name__ == '__main__':
    unittest.main()