#!/usr/bin/env python3
"""Shared department mapping and validation utilities."""

import json
from typing import Dict, List, Set, Tuple


def load_departments(path: str) -> Dict[str, List[str]]:
    with open(path, 'r', encoding='utf-8') as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise ValueError('Departments JSON must be an object')
    return data


def build_department_index(departments: Dict[str, List[str]]) -> Tuple[Dict[str, str], Set[str], Set[str]]:
    """
    Returns:
      group_map: normalized_member -> group_display_name
      group_slugs: set of normalized group display names
      all_valid_terms: set of all valid normalized terms (group slug + members)
    """
    from csv_line import norm

    group_map = {}
    group_slugs = set()
    all_valid_terms = set()

    for group_name, members in departments.items():
        g_slug = norm(group_name)
        group_slugs.add(g_slug)
        all_valid_terms.add(g_slug)

        for member in members:
            m_norm = norm(member)
            group_map[m_norm] = group_name
            all_valid_terms.add(m_norm)

    return group_map, group_slugs, all_valid_terms
