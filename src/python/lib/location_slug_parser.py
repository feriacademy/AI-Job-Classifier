#!/usr/bin/env python3
"""Location slug parser (port of src/perl/lib/LocationSlugParser.pm, v0.5.0).

Matches hyphen-joined location strings against a hierarchical dictionary of
countries/states/cities, using top-down and bottom-up tries so that any ordered
subset of ancestors may appear before or after a place's own alias.
"""

import re
import unicodedata

VERSION = '0.5.0'

# Words ignored only when they are not part of a recognised slug.
IGNORED_TOKEN = {
    'and', 'any', 'anywhere', 'at', 'from', 'home', 'hybrid', 'in',
    'locations', 'multiple', 'office', 'on', 'remote', 'site', 'onsite',
    'or', 'work', 'within',
}


class LocationSlugParser:
    def __init__(self, data=None, file=None, levels=None):
        if data is None:
            data = _load_dictionary(file)
        self.levels = dict(levels or {1: 'country', 2: 'state'})
        if data is not None and not isinstance(data, dict):
            raise ValueError('The location dictionary must have a HASH at its root')
        self.top_down_trie = {}
        self.bottom_up_trie = {}
        self._index_dictionary(data or {})

    # -- public ----------------------------------------------------------

    def parse(self, raw):
        normalized = _normalize(raw if raw is not None else '')
        if not normalized:
            return _empty_result()

        tokens = [t for t in re.split(r'-+', normalized) if t]
        if not tokens:
            return _empty_result()

        matches = self._scan_tokens(tokens)
        used_country_anchors = _apply_country_context(matches)
        _apply_area_hierarchy_contexts(matches)

        unresolved = _unmatched_tokens(tokens, matches)

        _remove_redundant_parents(matches)

        matches = [
            m for m in matches
            if not (id(m) in used_country_anchors and _is_country_only_match(m))
        ]

        matches.sort(key=lambda m: (m['start'], m['end'], m['alias']))

        return _build_result(matches, unresolved)

    # -- indexing --------------------------------------------------------

    def _index_dictionary(self, data):
        for country_key in sorted(data):
            country_node = data[country_key]
            if not isinstance(country_node, dict):
                continue

            country_record = self._make_record([(1, country_key)])
            country_info = {
                'depth': 1,
                'key': country_key,
                'record': country_record,
                'slugs': _node_slugs(country_node),
            }
            path = [country_info]
            self._index_path_sequences(path)
            self._walk_areas(country_node, path, 2)

    def _walk_areas(self, node, path, depth):
        for key in sorted(node):
            if key == 'slugs':
                continue
            child = node[key]
            if not isinstance(child, dict):
                continue

            record_path = [(p['depth'], p['key']) for p in path]
            record_path.append((depth, key))

            child_info = {
                'depth': depth,
                'key': key,
                'record': self._make_record(record_path),
                'slugs': _node_slugs(child),
            }
            child_path = path + [child_info]
            self._index_path_sequences(child_path)
            self._walk_areas(child, child_path, depth + 1)

    def _index_path_sequences(self, path):
        current = path[-1]
        ancestors = path[:-1]

        # Any ordered subset of ancestors may precede (top-down) or follow
        # (bottom-up) the node's own alias.
        for mask in range(1 << len(ancestors)):
            chosen = [a for i, a in enumerate(ancestors) if mask & (1 << i)]
            top_down = chosen + [current]
            _insert_sequence(self.top_down_trie, top_down, current['record'])
            _insert_sequence(
                self.bottom_up_trie, list(reversed(top_down)), current['record']
            )

    def _make_record(self, path):
        fields = {}
        canonical_path = []
        for depth, value in path:
            field = self.levels.get(depth, f'level-{depth}')
            canonical = _normalize(value)
            fields[field] = canonical
            canonical_path.append(canonical)
        return {
            'fields': fields,
            'country_id': canonical_path[0],
            'depth': len(canonical_path),
            'path': canonical_path,
        }

    # -- trie matching ---------------------------------------------------

    def _scan_tokens(self, tokens):
        matches = []
        position = 0
        last = len(tokens) - 1

        while position <= last:
            top_end, top_terminal = _longest_match(
                self.top_down_trie, tokens, position)
            bottom_end, bottom_terminal = _longest_match(
                self.bottom_up_trie, tokens, position)

            best_end = _later_end(top_end, bottom_end)
            if best_end is None:
                position += 1
                continue

            candidates = []
            if top_end is not None and top_end == best_end:
                candidates.extend(_terminal_candidates(top_terminal))
            if bottom_end is not None and bottom_end == best_end:
                candidates.extend(_terminal_candidates(bottom_terminal))

            alias = '-'.join(tokens[position:best_end + 1])
            matches.append({
                'start': position,
                'end': best_end,
                'alias': alias,
                'candidates': _dedupe_candidates(candidates),
            })
            # Consumed tokens are never considered again.
            position = best_end + 1

        return matches


# ---------------------------------------------------------------------------
# Trie construction
# ---------------------------------------------------------------------------

def _load_dictionary(path):
    if not path:
        raise ValueError('Pass either data => HASH or file => PATH')
    import json
    from pathlib import Path
    data = json.loads(Path(path).read_text(encoding='utf-8'))
    if not isinstance(data, dict):
        raise ValueError('The location dictionary must have a HASH at its root')
    return data


def _insert_sequence(trie, nodes, result_record):
    # A sequence cannot be formed when a node has no explicit slugs.
    if any(not node['slugs'] for node in nodes):
        return
    mentioned_depths = [node['depth'] for node in nodes]
    _insert_slug_combinations(trie, nodes, result_record, mentioned_depths, 0, [])


def _insert_slug_combinations(trie, nodes, record, mentioned_depths, index, chosen):
    if index == len(nodes):
        _add_trie_candidate(trie, '-'.join(chosen), record, mentioned_depths)
        return
    for slug in nodes[index]['slugs']:
        chosen.append(slug)
        _insert_slug_combinations(
            trie, nodes, record, mentioned_depths, index + 1, chosen)
        chosen.pop()


def _add_trie_candidate(trie, alias, record, mentioned_depths):
    node = trie
    for token in re.split(r'-+', alias):
        if not token:
            continue
        node = node.setdefault(token, {})

    record_key = _record_key(record)
    stored = node.setdefault('_candidates', {})
    candidate = stored.setdefault(
        record_key, {'record': record, 'mentioned_depths': set()})
    candidate['mentioned_depths'].update(mentioned_depths)


def _longest_match(trie, tokens, start):
    node = trie
    best_end = None
    best_terminal = None

    for index in range(start, len(tokens)):
        token = tokens[index]
        if token not in node:
            break
        node = node[token]
        if node.get('_candidates'):
            best_end = index
            best_terminal = node

    return best_end, best_terminal


def _terminal_candidates(terminal):
    if not terminal:
        return []
    stored = terminal.get('_candidates')
    if not stored:
        return []
    return [
        {'record': stored[key]['record'],
         'mentioned_depths': set(stored[key]['mentioned_depths'])}
        for key in sorted(stored)
    ]


def _later_end(left, right):
    if left is None:
        return right
    if right is None:
        return left
    return left if left > right else right


# ---------------------------------------------------------------------------
# Context and hierarchy resolution
# ---------------------------------------------------------------------------

def _apply_country_context(matches):
    anchors = []

    for match in matches:
        country_mentions = [
            c for c in match['candidates'] if 1 in c['mentioned_depths']
        ]
        if not country_mentions:
            continue

        # A one-token alias such as "Georgia" can be a country or a state.
        is_single_token = match['start'] == match['end']
        has_non_country = any(c['record']['depth'] > 1
                              for c in match['candidates'])
        if is_single_token and has_non_country:
            continue

        country_ids = sorted({c['record']['country_id']
                              for c in country_mentions})
        anchors.append({'match': match, 'country_ids': country_ids})

    used = set()

    for target in matches:
        if _is_country_only_match(target):
            continue

        nearby = [a for a in anchors if a['match'] is not target]
        if not nearby:
            continue

        all_country_ids = set()
        for anchor in nearby:
            all_country_ids.update(anchor['country_ids'])

        if len(all_country_ids) == 1:
            selected = nearby
        else:
            ranked = sorted(
                ((_distance(target, a['match']), i, a)
                 for i, a in enumerate(nearby)),
                key=lambda t: (t[0], t[1]),
            )
            nearest = ranked[0][0]
            selected = [a for dist, _, a in ranked if dist == nearest]

        context_countries = set()
        for anchor in selected:
            context_countries.update(anchor['country_ids'])

        compatible = [
            c for c in target['candidates']
            if c['record']['country_id'] in context_countries
        ]
        if not compatible:
            continue

        target['candidates'] = _dedupe_candidates(compatible)
        for anchor in selected:
            used.add(id(anchor['match']))

    return used


def _apply_area_hierarchy_contexts(matches):
    for child_match in matches:
        parent_matches = []

        for possible_parent in matches:
            if possible_parent is child_match:
                continue

            parent_records = [
                c['record'] for c in possible_parent['candidates']
                if any(_is_ancestor(c['record'], other['record'])
                       for other in child_match['candidates'])
            ]
            if not parent_records:
                continue

            parent_matches.append({
                'distance': _distance(child_match, possible_parent),
                'records': parent_records,
            })

        if not parent_matches:
            continue

        parent_matches.sort(key=lambda p: p['distance'])
        nearest_distance = parent_matches[0]['distance']
        nearest = []
        for p in parent_matches:
            if p['distance'] == nearest_distance:
                nearest.extend(p['records'])
        nearest = _dedupe_records(nearest)

        compatible_children = [
            c for c in child_match['candidates']
            if any(_is_ancestor(parent, c['record']) for parent in nearest)
        ]
        if compatible_children:
            child_match['candidates'] = _dedupe_candidates(compatible_children)

    # Keep only parent interpretations that actually qualify a matched child.
    for parent_match in matches:
        compatible_parents = []
        for candidate in parent_match['candidates']:
            parent = candidate['record']
            has_child = False
            for child_match in matches:
                if child_match is parent_match:
                    continue
                if any(_is_ancestor(parent, c['record'])
                       for c in child_match['candidates']):
                    has_child = True
                    break
            if has_child:
                compatible_parents.append(candidate)

        if compatible_parents:
            parent_match['candidates'] = _dedupe_candidates(compatible_parents)


def _remove_redundant_parents(matches):
    for parent_match in matches:
        kept = []
        for parent_candidate in parent_match['candidates']:
            parent = parent_candidate['record']
            redundant = False
            for child_match in matches:
                if child_match is parent_match:
                    continue
                for child_candidate in child_match['candidates']:
                    child = child_candidate['record']
                    if child['depth'] <= parent['depth']:
                        continue
                    if _is_ancestor(parent, child):
                        redundant = True
                        break
                if redundant:
                    break
            if not redundant:
                kept.append(parent_candidate)
        parent_match['candidates'] = kept

    matches[:] = [m for m in matches if m['candidates']]


def _is_ancestor(parent, child):
    if parent['depth'] >= child['depth']:
        return False
    for index, value in enumerate(parent['path']):
        if value != child['path'][index]:
            return False
    return True


def _is_country_only_match(match):
    return not any(c['record']['depth'] > 1 for c in match['candidates'])


# ---------------------------------------------------------------------------
# Result construction and helpers
# ---------------------------------------------------------------------------

def _unmatched_tokens(tokens, matches):
    covered = [False] * len(tokens)
    for match in matches:
        for index in range(match['start'], match['end'] + 1):
            covered[index] = True

    unknown = []
    seen = set()
    for index, token in enumerate(tokens):
        if covered[index] or token in IGNORED_TOKEN:
            continue
        if token in seen:
            continue
        seen.add(token)
        unknown.append(token)
    return unknown


def _build_result(matches, unresolved):
    locations = []
    equivocals = []
    seen = set()

    for match in matches:
        records = _most_specific_records(
            _dedupe_records([c['record'] for c in match.get('candidates') or []])
        )
        if not records:
            continue

        signature = '\x1d'.join(sorted(_record_key(r) for r in records))
        if signature in seen:
            continue
        seen.add(signature)

        public = [
            dict(record['fields'], **{'matched-slug': match['alias']})
            for record in records
        ]
        if len(public) > 1:
            equivocals.append(public)
        else:
            locations.append(public[0])

    has_location = bool(locations or equivocals)
    if unresolved:
        status = 'partial' if has_location else 'unresolved'
    else:
        status = 'resolved' if has_location else 'empty'

    return {
        'status': status,
        'locations': locations,
        'equivocals': equivocals,
        'unresolved': list(unresolved),
    }


def _most_specific_records(records):
    specific = []
    for record in records:
        dominated = False
        for other in records:
            if _record_key(other) == _record_key(record):
                continue
            if other['depth'] <= record['depth']:
                continue
            if _is_ancestor(record, other):
                dominated = True
                break
        if not dominated:
            specific.append(record)
    return specific


def _empty_result():
    return {'status': 'empty', 'locations': [], 'equivocals': [],
            'unresolved': []}


def _dedupe_candidates(candidates):
    by_record = {}
    for candidate in candidates:
        key = _record_key(candidate['record'])
        stored = by_record.get(key)
        if stored is None:
            stored = {'record': candidate['record'],
                      'mentioned_depths': set()}
            by_record[key] = stored
        stored['mentioned_depths'].update(
            candidate.get('mentioned_depths') or set())
    return [by_record[key] for key in sorted(by_record)]


def _dedupe_records(records):
    seen = set()
    out = []
    for record in records:
        key = _record_key(record)
        if key in seen:
            continue
        seen.add(key)
        out.append(record)
    return out


def _record_key(record):
    return '\x1e'.join(record['path'])


def _as_array(value):
    if value is None:
        return []
    if isinstance(value, list):
        return value
    return [value]


def _node_slugs(node):
    seen = set()
    slugs = []
    for slug in _as_array(node.get('slugs')):
        normalized = _normalize(slug)
        if not normalized or normalized in seen:
            continue
        seen.add(normalized)
        slugs.append(normalized)
    return slugs


def _normalize(value):
    if value is None:
        return ''
    value = str(value).lower()
    value = value.replace('ß', 'ss')
    value = unicodedata.normalize('NFD', value)
    value = ''.join(ch for ch in value
                    if not unicodedata.category(ch).startswith('M'))
    value = re.sub(r'[^a-z0-9]+', '-', value)
    value = re.sub(r'^-|-$', '', value)
    value = re.sub(r'-{2,}', '-', value)
    return value


def _distance(left, right):
    if _overlaps(left, right):
        return 0
    if right['end'] < left['start']:
        return left['start'] - right['end'] - 1
    return right['start'] - left['end'] - 1


def _overlaps(left, right):
    return (left['start'] <= right['end']
            and right['start'] <= left['end'])
