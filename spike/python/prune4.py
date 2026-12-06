#!/usr/bin/env python3
"""Remove geographic slugs that do not fit their JSON node's geography."""

from __future__ import annotations

import json
import re
import sys
from collections import defaultdict
from pathlib import Path

try:
    import geonamescache
    import pycountry
    from unidecode import unidecode
except ImportError as exc:
    print(
        f"Missing dependency: {exc.name}. Install dependencies with: "
        "python -m pip install -r requirements.txt",
        file=sys.stderr,
    )
    raise SystemExit(2)


def norm(value: str) -> str:
    """Normalize exactly like the supplied Perl norm() function."""
    value = unidecode(str(value)).lower()
    value = re.sub(r"[^a-z]", " ", value)
    value = re.sub(r"^\s+|\s+$", "", value)
    return re.sub(r"\s+", "-", value)


def words(value: str) -> tuple[str, ...]:
    """Return normalized hyphen-separated tokens for phrase matching."""
    normalized = norm(value)
    return tuple(normalized.split("-")) if normalized else ()


class Geography:
    def __init__(self, config: dict):
        self.config = config
        # The root ID is structural; all root aliases come from geo_data.json.
        self.root_id = config.get("root_id", "earth")
        self.places: dict[str, dict] = {
            self.root_id: {
                "id": self.root_id,
                "name": config.get("root_name", self.root_id),
                "type": "root",
                "parent": None,
            }
        }
        self.aliases: dict[tuple[str, ...], dict[str, dict]] = defaultdict(dict)
        root_aliases = [self.root_id, *config.get("root_aliases", [])]
        for alias in root_aliases:
            phrase = words(alias)
            if phrase:
                self.aliases[phrase][self.root_id] = self.places[self.root_id]
        self.subdivision_codes: dict[str, dict[str, dict]] = defaultdict(dict)
        self.max_alias_words = 1

        self._add_custom_places()
        self._add_countries()
        self._add_subdivisions()
        self._add_cities()
        self._validate_hierarchy()

    def _add_place(self, place: dict, aliases=()):
        place_id = place["id"]
        if place_id in self.places:
            raise ValueError(f"Duplicate geography id: {place_id}")
        parent = place.get("parent") or self.root_id
        self.places[place_id] = {**place, "parent": parent}
        for alias in aliases:
            phrase = words(alias)
            if not phrase:
                continue
            if place.get("type") == "city" and len("".join(phrase)) < 3:
                continue
            self.aliases[phrase][place_id] = self.places[place_id]
            self.max_alias_words = max(self.max_alias_words, len(phrase))

    def _add_custom_places(self):
        for item in self.config.get("custom_places", []):
            place_id = item.get("id")
            if not place_id:
                raise ValueError("Every custom_places entry needs an 'id'")
            names = [item.get("name", place_id), place_id, *item.get("aliases", [])]
            self._add_place(
                {
                    "id": place_id,
                    "name": item.get("name", place_id),
                    "type": item.get("type", "region"),
                    "parent": item.get("parent", self.root_id),
                },
                (name for name in names if name),
            )

    def _add_countries(self):
        parent_map = self.config.get("country_parents", {})
        aliases_map = self.config.get("country_aliases", {})
        # pycountry supplies standardized names. Non-standard, legacy, or
        # slug-specific names belong in geo_data.json under country_aliases.
        known_codes = {country.alpha_2 for country in pycountry.countries}
        unknown_alias_codes = sorted(set(aliases_map) - known_codes)
        if unknown_alias_codes:
            raise ValueError(
                "country_aliases contains unknown ISO alpha-2 codes: "
                + ", ".join(unknown_alias_codes)
            )

        for country in pycountry.countries:
            configured_aliases = aliases_map.get(country.alpha_2, [])
            if isinstance(configured_aliases, str):
                configured_aliases = [configured_aliases]
            names = [
                country.name,
                getattr(country, "official_name", None),
                getattr(country, "common_name", None),
                *configured_aliases,
            ]
            self._add_place(
                {
                    "id": country.alpha_2,
                    "name": country.name,
                    "type": "country",
                    "parent": parent_map.get(country.alpha_2, self.root_id),
                    "country_code": country.alpha_2,
                },
                (name for name in names if name),
            )

    def _add_subdivisions(self):
        """Register ISO subdivisions plus aliases configured in geo_data.json."""
        subdivisions = list(pycountry.subdivisions)
        aliases_map = self.config.get("subdivision_aliases", {})
        known_codes = {subdivision.code for subdivision in subdivisions}
        unknown_alias_codes = sorted(set(aliases_map) - known_codes)
        if unknown_alias_codes:
            raise ValueError(
                "subdivision_aliases contains unknown ISO subdivision codes: "
                + ", ".join(unknown_alias_codes)
            )

        # First pass: register every subdivision under its country. Parent
        # subdivisions may appear later in pycountry's iteration order.
        for subdivision in subdivisions:
            country_id = subdivision.country_code
            if country_id not in self.places:
                continue

            configured_aliases = aliases_map.get(subdivision.code, [])
            if isinstance(configured_aliases, str):
                configured_aliases = [configured_aliases]
            names = [subdivision.name, *configured_aliases]
            # Some official names carry administrative suffixes. Add a plain
            # display-name alias too (e.g. "Shanghai Shi" -> "Shanghai").
            short_name = re.sub(
                r"\s+(?:Shi|Sheng|Zizhiqu|SAR)$",
                "",
                subdivision.name,
                flags=re.IGNORECASE,
            ).strip()
            if short_name and short_name != subdivision.name:
                names.append(short_name)

            self._add_place(
                {
                    "id": subdivision.code,
                    "name": subdivision.name,
                    "type": "subdivision",
                    "parent": country_id,
                    "country_code": country_id,
                },
                names,
            )

            # Postal/administrative abbreviations (BC, SK, OR, etc.) are
            # considered only near a recognized city in slug text.
            suffix = subdivision.code.split("-", 1)[-1].casefold()
            if len(suffix) == 2 and suffix.isalpha():
                self.subdivision_codes[suffix][subdivision.code] = self.places[subdivision.code]

        # Second pass: respect ISO subdivision parent_code where present.
        # Example: Bangladesh district BD-13 is nested under division BD-C.
        for subdivision in subdivisions:
            parent_code = getattr(subdivision, "parent_code", None)
            if parent_code and subdivision.code in self.places and parent_code in self.places:
                self.places[subdivision.code]["parent"] = parent_code

    def _add_cities(self):
        cache = geonamescache.GeonamesCache(min_city_population=5000)
        parent_overrides = self.config.get("city_parent_overrides", {})
        for city in cache.get_cities().values():
            country_code = city.get("countrycode")
            if country_code not in self.places:
                continue

            city_name = city.get("name", "")
            admin1 = city.get("admin1code", "")
            override = parent_overrides.get(
                f"{country_code}|{city_name}|{admin1}",
                parent_overrides.get(f"{country_code}|{city_name}"),
            )
            subdivision = pycountry.subdivisions.get(code=f"{country_code}-{admin1}")
            parent = override or (subdivision.code if subdivision else country_code)
            if parent not in self.places:
                raise ValueError(
                    f"Unknown city parent {parent!r} for {country_code}|{city_name}"
                )

            geoname_id = str(city.get("geonameid", f"{country_code}:{city_name}"))
            aliases = [city_name, city.get("asciiname")]
            aliases.extend(city.get("alternatenames") or [])
            self._add_place(
                {
                    "id": f"city:{geoname_id}",
                    "name": city_name,
                    "type": "city",
                    "parent": parent,
                    "country_code": country_code,
                    "population": city.get("population", 0) or 0,
                },
                (name for name in aliases if name),
            )

    def _validate_hierarchy(self):
        for place_id, place in self.places.items():
            parent = place.get("parent")
            if parent is not None and parent not in self.places:
                raise ValueError(
                    f"Unknown parent {parent!r} configured for geography {place_id!r}"
                )
            seen = {place_id}
            current = parent
            while current is not None:
                if current in seen:
                    raise ValueError(f"Geography hierarchy contains a cycle at {current!r}")
                seen.add(current)
                current = self.places[current].get("parent")

    def within(self, place_id: str, ancestor_id: str) -> bool:
        """True when place_id equals or is nested under ancestor_id."""
        current = place_id
        while current is not None:
            if current == ancestor_id:
                return True
            current = self.places[current].get("parent")
        return False

    def _resolve_node(self, path: tuple[str, ...], inherited_geo: str | None):
        """Resolve a node name, including compound names such as china-shanghai."""
        path_key = ".".join(path)
        explicit = self.config.get("node_geographies", {}).get(path_key)
        if explicit:
            if explicit not in self.places:
                raise ValueError(
                    f"node_geographies[{path_key!r}] refers to unknown id {explicit!r}. "
                    "Use a valid ISO country code (e.g. 'CN') or ISO subdivision "
                    "code (e.g. 'CN-SH'), or a custom_places id."
                )
            if inherited_geo and not self.within(explicit, inherited_geo):
                raise ValueError(
                    f"Node {path_key!r} maps to {explicit!r}, outside parent {inherited_geo!r}"
                )
            return explicit

        tokens = words(path[-1])
        if not tokens:
            return None

        # Find geographic phrases inside the node key. This lets names such as
        # "china-shanghai" resolve to CN-SH without a manual mapping.
        mention_sets = []
        i = 0
        while i < len(tokens):
            match = None
            for size in range(min(self.max_alias_words, len(tokens) - i), 0, -1):
                phrase = tuple(tokens[i:i + size])
                candidates = [
                    place for place in self.aliases.get(phrase, {}).values()
                    if place["type"] != "city"
                ]
                if candidates:
                    match = (size, candidates)
                    break
            if match is None:
                i += 1
                continue
            size, candidates = match
            if inherited_geo:
                candidates = [
                    place for place in candidates
                    if self.within(place["id"], inherited_geo)
                ]
            if candidates:
                mention_sets.append({place["id"] for place in candidates})
            i += size

        if not mention_sets:
            return None

        # A compound node is valid only when all recognized place mentions
        # can describe one containment chain. Pick the most specific common
        # descendant (China + Shanghai -> CN-SH).
        all_ids = set.union(*mention_sets)
        compatible = [
            place_id for place_id in all_ids
            if all(
                any(self.within(place_id, candidate_id) for candidate_id in candidates)
                for candidates in mention_sets
            )
        ]
        if not compatible:
            found = ", ".join(sorted(all_ids))
            raise ValueError(
                f"Conflicting geography in node {path_key!r}: {found}. "
                "The locations do not form one containment chain. "
                "Add an explicit node_geographies mapping if the node name is non-geographic."
            )

        deepest_depth = max(self._depth(place_id) for place_id in compatible)
        deepest = sorted(
            place_id for place_id in compatible
            if self._depth(place_id) == deepest_depth
        )
        if len(deepest) != 1:
            raise ValueError(
                f"Ambiguous geography for node {path_key!r}: {', '.join(deepest)}. "
                "Add an explicit node_geographies mapping."
            )
        return deepest[0]

    def _depth(self, place_id: str) -> int:
        depth = 0
        current = place_id
        while current is not None:
            depth += 1
            current = self.places[current].get("parent")
        return depth

    @staticmethod
    def _span_distance(a: dict, b: dict) -> int:
        if a["end"] <= b["start"]:
            return b["start"] - a["end"]
        if b["end"] <= a["start"]:
            return a["start"] - b["end"]
        return 0

    def find_mentions(self, slug: str) -> list[dict]:
        tokens = words(slug)
        if not tokens:
            return []

        mentions = []
        i = 0
        while i < len(tokens):
            match = None
            for size in range(min(self.max_alias_words, len(tokens) - i), 0, -1):
                phrase = tuple(tokens[i:i + size])
                candidates = self.aliases.get(phrase)
                if candidates:
                    match = (size, list(candidates.values()))
                    break
            if match is None:
                i += 1
                continue
            size, candidates = match
            mentions.append({
                "start": i,
                "end": i + size,
                "candidates": candidates,
            })
            i += size

        # Add two-letter subdivision codes (e.g. BC, SK, OR) only near a
        # recognized city name, to avoid treating ordinary words as places.
        city_mentions = [
            m for m in mentions
            if any(p["type"] == "city" for p in m["candidates"])
        ]
        for index, token in enumerate(tokens):
            code_candidates = self.subdivision_codes.get(token)
            if not code_candidates:
                continue
            if any(m["start"] <= index < m["end"] for m in mentions):
                continue
            close_to_city = any(
                min(abs(index - m["start"]), abs(index - (m["end"] - 1))) <= 4
                for m in city_mentions
            )
            if close_to_city:
                mentions.append({
                    "start": index,
                    "end": index + 1,
                    "candidates": list(code_candidates.values()),
                })

        mentions.sort(key=lambda m: (m["start"], m["end"]))
        return mentions

    def _candidate_ids_for_mention(
        self, mention: dict, all_mentions: list[dict], parent_geo: str
    ) -> set[str]:
        candidates = mention["candidates"]
        city_candidates = [p for p in candidates if p["type"] == "city"]
        non_city_candidates = [p for p in candidates if p["type"] != "city"]
        selected_city_ids = {p["id"] for p in city_candidates}

        if city_candidates:
            nearby_states = []
            nearby_countries = []
            for other in all_mentions:
                if other is mention:
                    continue
                distance = self._span_distance(mention, other)
                if distance > 6:
                    continue
                for place in other["candidates"]:
                    if place["type"] == "subdivision":
                        nearby_states.append((distance, place["id"]))
                    elif place["type"] == "country":
                        nearby_countries.append((distance, place["id"]))

            constraints = []
            for clues in (nearby_states, nearby_countries):
                if clues:
                    nearest = min(distance for distance, _ in clues)
                    clue_ids = {place_id for distance, place_id in clues if distance == nearest}
                    matches = {
                        city_id for city_id in selected_city_ids
                        if any(self.within(city_id, clue_id) for clue_id in clue_ids)
                    }
                    if matches:
                        constraints.append(matches)

            local_context_exists = bool(nearby_states or nearby_countries)
            if constraints:
                narrowed = set.intersection(*constraints)
                if narrowed:
                    selected_city_ids = narrowed
            elif not local_context_exists:
                in_parent = {
                    city_id for city_id in selected_city_ids
                    if self.within(city_id, parent_geo)
                }
                if in_parent:
                    selected_city_ids = in_parent

        return ({p["id"] for p in non_city_candidates} | selected_city_ids)

    def slug_is_valid(self, slug: str, parent_geo: str) -> bool:
        mentions = self.find_mentions(slug)
        if not mentions:
            return True  # No recognized geographic phrase: leave it unchanged.

        candidate_sets = [
            self._candidate_ids_for_mention(mention, mentions, parent_geo)
            for mention in mentions
        ]
        candidate_sets = [
            {place_id for place_id in candidates if self.within(place_id, parent_geo)}
            for candidates in candidate_sets
        ]
        if any(not candidates for candidates in candidate_sets):
            return False

        # In a tree, a set of places forms one containment chain exactly when
        # every selected place is an ancestor of one common deepest place.
        all_candidates = set.union(*candidate_sets)
        for deepest in all_candidates:
            if all(
                any(self.within(deepest, candidate) for candidate in candidates)
                for candidates in candidate_sets
            ):
                return True
        return False

    def prune(self, document):
        unresolved = []

        def visit(value, path=(), inherited_geo=None):
            if isinstance(value, dict):
                current_geo = inherited_geo
                if path:
                    current_geo = self._resolve_node(path, inherited_geo) or inherited_geo

                if "slugs" in value:
                    if current_geo is None:
                        unresolved.append(".".join(path) or "<root>")
                    else:
                        slugs = value["slugs"]
                        if not isinstance(slugs, list):
                            raise ValueError(f"'slugs' must be a list at {'.'.join(path)}")
                        value["slugs"] = [
                            slug for slug in slugs
                            if not isinstance(slug, str) or self.slug_is_valid(slug, current_geo)
                        ]

                for key, child in value.items():
                    if key != "slugs":
                        visit(child, path + (str(key),), current_geo)
            elif isinstance(value, list):
                for index, child in enumerate(value):
                    visit(child, path + (str(index),), inherited_geo)

        visit(document)
        if unresolved:
            paths = "\n  - ".join(unresolved)
            raise ValueError(
                "Cannot determine geography for these nodes (listed together to avoid "
                "fixing them one at a time):\n  - " + paths +
                "\nAdd their full JSON paths to node_geographies, or give their parent "
                "node a resolvable geography."
            )
        return document


def main():
    if len(sys.argv) != 2:
        print(f"Usage: {Path(sys.argv[0]).name} geo_data.json < input.json > output.json", file=sys.stderr)
        return 2

    try:
        with open(sys.argv[1], "r", encoding="utf-8") as file:
            config = json.load(file)
        document = json.load(sys.stdin)
        result = Geography(config).prune(document)
        json.dump(result, sys.stdout, ensure_ascii=False, indent=2)
        sys.stdout.write("\n")
    except (OSError, json.JSONDecodeError, ValueError) as exc:
        print(f"prune.py: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
