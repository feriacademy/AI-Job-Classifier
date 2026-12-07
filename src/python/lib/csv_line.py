#!/usr/bin/env python3
"""Shared CSV line parsing and writing utilities."""

import csv
import io
import re
from typing import List, Optional


def norm(text: str) -> str:
    r"""
    Normalize text for comparison: lowercase, replace non-letters with space,
    trim, collapse whitespace runs to hyphen.
    Matches Perl: lc; s/[^a-z\s]/ /g; s/^\s+|\s+$//g; s/\s+/-g;
    """
    if not text:
        return ''
    text = text.lower()
    text = re.sub(r'[^a-z\s]', ' ', text, flags=re.ASCII)
    text = text.strip()
    text = re.sub(r'\s+', '-', text, flags=re.ASCII)
    return text


def parse_line(line: str) -> List[str]:
    """
    Parse a single CSV line with strict parsing (unbalanced quotes raise).
    Strips trailing \r?\n before parsing.
    """
    # Strip only trailing \r\n like Perl does
    clean = line.rstrip('\r\n')
    if not clean:
        return []
    reader = csv.reader(io.StringIO(clean), strict=True)
    row = next(reader)
    return row


def write_line(row: List[str]) -> str:
    """
    Write a row to CSV line with proper quoting.
    Returns line with trailing newline.
    """
    output = io.StringIO()
    writer = csv.writer(output, lineterminator='')
    writer.writerow(row)
    return output.getvalue() + '\n'