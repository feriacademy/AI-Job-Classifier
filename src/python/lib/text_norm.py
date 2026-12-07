#!/usr/bin/env python3
"""Shared text normalization utilities (unidecode-based)."""

import re
from typing import Optional

try:
    from unidecode import unidecode
except ImportError:
    def unidecode(text: str) -> str:
        """Fallback: strip accents via NFKD decomposition."""
        import unicodedata
        normalized = unicodedata.normalize('NFKD', text)
        return ''.join(c for c in normalized if not unicodedata.combining(c))


# Arrangement words stripped by parse-location.pl
_REMOTE_WORDS = [
    'remote', 'home-office', 'work-from-home', 'home-based',
    'home', 'office', 'onsite', 'on-site', 'hybrid', 'days', 'week'
]
_RMRGX = '|'.join(re.escape(w) for w in _REMOTE_WORDS)


def rm_norm(text: str) -> str:
    """
    Normalize after stripping arrangement words.
    Matches parse-location.pl rm_norm.
    """
    if not text:
        return ''
    text = unidecode(text).lower()
    text = re.sub(r'\b(?:' + _RMRGX + r')\b', '', text, flags=re.I | re.ASCII)
    text = re.sub(r'[^a-z]', ' ', text, flags=re.ASCII)
    text = text.strip()
    text = re.sub(r'\s+', '-', text, flags=re.ASCII)
    return text


def norm(text: str) -> str:
    """
    Normalize text for comparison: unidecode, lowercase, replace non-letters
    with space, trim, collapse whitespace to hyphen.
    Matches parse-location.pl norm.
    """
    if not text:
        return ''
    text = unidecode(text).lower()
    text = re.sub(r'[^a-z]', ' ', text, flags=re.ASCII)
    text = text.strip()
    text = re.sub(r'\s+', '-', text, flags=re.ASCII)
    return text