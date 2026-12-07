#!/usr/bin/env python3
"""Tests for LocationSlugParser (port of tests/perl/unit/LocationSlugParser.t)."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'src' / 'python' / 'lib'))
from location_slug_parser import LocationSlugParser


class TestLocationSlugParser(unittest.TestCase):
    def setUp(self):
        self.data = {
            'georgia': {
                'slugs': ['georgia', 'ge'],
            },
            'united-states': {
                'slugs': ['united-states', 'usa', 'us'],
                'georgia': {'slugs': ['georgia', 'us-ga']},
                'illinois': {
                    'slugs': ['illinois', 'il'],
                    'springfield': {'slugs': ['springfield']},
                },
                'massachusetts': {
                    'slugs': ['massachusetts', 'ma'],
                    'springfield': {'slugs': ['springfield']},
                },
                'california': {
                    'slugs': ['california'],
                    'san-jose': {'slugs': ['san-jose-ca']},
                },
            },
            'costa-rica': {
                'slugs': ['costa-rica', 'cr'],
                'san-jose': {'slugs': ['san-jose']},
            },
            'germany': {
                'slugs': ['germany', 'deutschland'],
                'berlin': {'slugs': ['berlin']},
                'hamburg': {'slugs': ['hamburg']},
                'hesse': {
                    'slugs': ['hesse'],
                    'frankfurt-am-main': {
                        'slugs': ['frankfurt-am-main', 'frankfurt']
                    },
                },
                'bavaria': {
                    'slugs': ['bavaria'],
                    'munich': {'slugs': ['munchen']},
                },
                'baden-wurttemberg': {
                    'slugs': ['baden-wurttemberg'],
                    'stuttgart': {'slugs': ['stuttgart']},
                },
                'north-rhine-westphalia': {
                    'slugs': ['north-rhine-westphalia'],
                    'cologne': {'slugs': ['koln']},
                },
            },
            'france': {
                'slugs': ['france'],
                'paris': {'slugs': ['paris']},
            },
            'vietnam': {
                'slugs': ['vietnam'],
                'hanoi': {'slugs': ['hanoi', 'hanoi-or-ho-chi-minh-city']},
                'ho-chi-minh-city': {
                    'slugs': ['ho-chi-minh-city', 'hanoi-or-ho-chi-minh-city'],
                },
            },
        }
        self.parser = LocationSlugParser(
            data=self.data,
            levels={1: 'country', 2: 'state', 3: 'city'},
        )

    def only_location(self, result, description):
        self.assertEqual(len(result['locations']), 1,
                         f'{description}: exactly one location')
        self.assertEqual(len(result['equivocals']), 0,
                         f'{description}: no equivocal group')
        return result['locations'][0]

    def test_frankfurt_parsing(self):
        r1 = self.parser.parse('frankfurt-am-main-germany')
        loc1 = self.only_location(r1, 'full place name with country suffix')
        self.assertEqual(loc1['country'], 'germany')
        self.assertEqual(loc1['state'], 'hesse')
        self.assertEqual(loc1['city'], 'frankfurt-am-main')
        self.assertEqual(loc1['matched-slug'], 'frankfurt-am-main-germany')

        r2 = self.parser.parse('germany-frankfurt-am-main')
        loc2 = self.only_location(r2, 'full place name with country prefix')
        self.assertEqual(loc2['city'], 'frankfurt-am-main')

        r3 = self.parser.parse('frankfurt-germany')
        loc3 = self.only_location(r3, 'short place alias with country')
        self.assertEqual(loc3['city'], 'frankfurt-am-main')

    def test_multi_locations(self):
        multi = self.parser.parse(
            'berlin-frankfurt-am-main-hamburg-koln-munchen-stuttgart'
        )
        self.assertEqual(multi['status'], 'resolved')
        self.assertEqual(len(multi['locations']), 6)
        self.assertEqual(
            [m.get('city') or m.get('state') for m in multi['locations']],
            ['berlin', 'frankfurt-am-main', 'hamburg', 'cologne', 'munich',
             'stuttgart']
        )

    def test_multi_with_country(self):
        res = self.parser.parse('berlin-frankfurt-am-main-hamburg-germany')
        self.assertEqual(res['status'], 'resolved')
        self.assertEqual(len(res['locations']), 3)
        self.assertEqual(
            [m['country'] for m in res['locations']],
            ['germany', 'germany', 'germany']
        )

    def test_country_pairs(self):
        res = self.parser.parse('berlin-germany-paris-france')
        self.assertEqual(res['status'], 'resolved')
        self.assertEqual(len(res['locations']), 2)
        self.assertEqual(
            [m.get('city') or m.get('state') for m in res['locations']],
            ['berlin', 'paris']
        )

    def test_ambiguity_georgia(self):
        res = self.parser.parse('georgia')
        self.assertEqual(res['status'], 'resolved')
        self.assertEqual(len(res['locations']), 0)
        self.assertEqual(len(res['equivocals']), 1)
        self.assertEqual(len(res['equivocals'][0]), 2)

        res_us = self.parser.parse('georgia-usa')
        loc = self.only_location(res_us, 'country-qualified ambiguous area')
        self.assertEqual(loc['country'], 'united-states')
        self.assertEqual(loc['state'], 'georgia')

    def test_springfield(self):
        res = self.parser.parse('springfield')
        self.assertEqual(len(res['equivocals']), 1)

        res_il = self.parser.parse('springfield-il')
        loc = self.only_location(res_il, 'Springfield with IL')
        self.assertEqual(loc['country'], 'united-states')
        self.assertEqual(loc['state'], 'illinois')
        self.assertEqual(loc['city'], 'springfield')

    def test_san_jose(self):
        s1 = self.only_location(self.parser.parse('san-jose'), 'short san jose')
        self.assertEqual(s1['country'], 'costa-rica')

        s2 = self.only_location(self.parser.parse('san-jose-ca'), 'long san jose')
        self.assertEqual(s2['country'], 'united-states')
        self.assertEqual(s2['state'], 'california')

    def test_statuses(self):
        self.assertEqual(self.parser.parse('munchen-unknown')['status'], 'partial')
        self.assertEqual(self.parser.parse('unknown')['status'], 'unresolved')
        self.assertEqual(self.parser.parse('remote-germany')['status'], 'resolved')
        self.assertEqual(self.parser.parse('')['status'], 'empty')

    def test_accents(self):
        accent_parser = LocationSlugParser(
            data={'germany': {'slugs': ['germany'],
                              'munich': {'slugs': ['munchen']}}}
        )
        res = accent_parser.parse('München')
        self.assertEqual(res['locations'][0]['state'], 'munich')


if __name__ == '__main__':
    unittest.main()