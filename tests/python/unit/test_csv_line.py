#!/usr/bin/env python3
"""Unit tests for csv_line module."""

import io
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'src' / 'python'))

from lib.csv_line import parse_line, write_line


class TestCsvLine(unittest.TestCase):
    def test_parse_simple(self):
        row = parse_line('a,b,c')
        self.assertEqual(row, ['a', 'b', 'c'])

    def test_parse_quoted(self):
        row = parse_line('a,"b,c",d')
        self.assertEqual(row, ['a', 'b,c', 'd'])

    def test_parse_empty_fields(self):
        row = parse_line('a,,c')
        self.assertEqual(row, ['a', '', 'c'])

    def test_parse_unbalanced_quote_raises(self):
        with self.assertRaises(Exception):
            parse_line('a,"unclosed,b')

    def test_write_line(self):
        out = write_line(['a', 'b,c', 'd'])
        self.assertEqual(out, 'a,"b,c",d\n')

    def test_write_empty_fields(self):
        out = write_line(['a', '', 'c'])
        self.assertEqual(out, 'a,,c\n')

    def test_round_trip(self):
        original = 'a,"b,c",d'
        row = parse_line(original)
        written = write_line(row)
        # Re-parse and compare
        reparsed = parse_line(written.rstrip('\n'))
        self.assertEqual(row, reparsed)

    def test_round_trip_with_unicode(self):
        original = 'a,"b,üñíçödé",d'
        row = parse_line(original)
        written = write_line(row)
        reparsed = parse_line(written.rstrip('\n'))
        self.assertEqual(row, reparsed)


if __name__ == '__main__':
    unittest.main()