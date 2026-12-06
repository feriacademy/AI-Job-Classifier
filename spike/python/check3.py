import json
import math
import re
import sys
import unicodedata

import geonamescache
import pycountry


def words(text):
    """Normalize text into comparable, ASCII word tokens."""
    text = unicodedata.normalize("NFKD", text)
    text = text.encode("ascii", "ignore").decode("ascii")
    return re.findall(r"[a-z0-9]+", text.casefold())


# Each normalized phrase maps to one or more possible places.
aliases = {}
us_state_codes = {}


def place_key(place):
    return json.dumps(place, sort_keys=True, ensure_ascii=False)


def add(alias, place, population=0):
    phrase = tuple(words(alias))
    if not phrase:
        return

    # Avoid very short city aliases, which create many false matches.
    if place["type"] == "city" and len("".join(phrase)) < 3:
        return

    aliases.setdefault(phrase, {})[place_key(place)] = {
        "place": place,
        "population": population or 0,
    }


# Countries
for country in pycountry.countries:
    place = {
        "type": "country",
        "country": country.name,
        "country_code": country.alpha_2,
        "subdivision": None,
        "subdivision_code": None,
        "city": None,
    }

    for name in (
        country.name,
        getattr(country, "official_name", None),
        getattr(country, "common_name", None),
    ):
        if name:
            add(name, place)


# Common country aliases
country_aliases = {
    "US": ["US", "USA", "U.S.", "U.S.A.", "United States of America"],
    "GB": ["UK", "U.K.", "Britain", "Great Britain"],
    "KR": ["South Korea"],
    "KP": ["North Korea"],
}

for code, names in country_aliases.items():
    country = pycountry.countries.get(alpha_2=code)
    if country:
        place = {
            "type": "country",
            "country": country.name,
            "country_code": code,
            "subdivision": None,
            "subdivision_code": None,
            "city": None,
        }
        for name in names:
            add(name, place)


# ISO-listed subdivisions, including states and provinces
for subdivision in pycountry.subdivisions:
    country = pycountry.countries.get(alpha_2=subdivision.country_code)
    if not country:
        continue

    add(
        subdivision.name,
        {
            "type": "subdivision",
            "country": country.name,
            "country_code": subdivision.country_code,
            "subdivision": subdivision.name,
            "subdivision_code": subdivision.code,
            "city": None,
        },
    )


# U.S. states and postal abbreviations
gc = geonamescache.GeonamesCache(min_city_population=5000)
states = gc.get_us_states()

for code, state in states.items():
    subdivision = pycountry.subdivisions.get(code=f"US-{code}")
    place = {
        "type": "subdivision",
        "country": "United States",
        "country_code": "US",
        "subdivision": state["name"],
        "subdivision_code": subdivision.code if subdivision else f"US-{code}",
        "city": None,
    }

    add(state["name"], place)
    us_state_codes[code.casefold()] = place


# Cities and alternate names
countries = gc.get_countries()

for city in gc.get_cities().values():
    country_code = city.get("countrycode")
    country = countries.get(country_code)
    if not country:
        continue

    admin1 = city.get("admin1code", "")
    subdivision = pycountry.subdivisions.get(
        code=f"{country_code}-{admin1}"
    )

    place = {
        "type": "city",
        "country": country["name"],
        "country_code": country_code,
        "subdivision": subdivision.name if subdivision else None,
        "subdivision_code": subdivision.code if subdivision else None,
        "city": city["name"],
    }

    population = city.get("population", 0) or 0
    add(city["name"], place, population)

    for alternate in city.get("alternatenames") or []:
        add(alternate, place, population)


max_phrase_words = max((len(phrase) for phrase in aliases), default=1)


def find_mentions(tokens):
    """Find longest non-overlapping matches, retaining their token positions."""
    mentions = []
    i = 0

    while i < len(tokens):
        match = None

        for size in range(min(max_phrase_words, len(tokens) - i), 0, -1):
            phrase = tuple(tokens[i:i + size])
            if phrase in aliases:
                match = (phrase, size)
                break

        if match is None:
            i += 1
            continue

        phrase, size = match
        mentions.append({
            "start": i,
            "end": i + size,
            "matched": " ".join(phrase),
            "candidates": list(aliases[phrase].values()),
            "is_state_code": False,
        })
        i += size

    return mentions


def distance(a, b):
    """Token distance between two non-overlapping spans."""
    if a["end"] <= b["start"]:
        return b["start"] - a["end"]
    if b["end"] <= a["start"]:
        return a["start"] - b["end"]
    return 0


def detect(line):
    tokens = words(line)
    if not tokens:
        return []

    mentions = find_mentions(tokens)

    # Treat a U.S. postal abbreviation as a state clue only when it is close
    # to another recognized place mention. This reduces false positives for
    # ordinary words such as "in" or abbreviations used in other contexts.
    for index, token in enumerate(tokens):
        place = us_state_codes.get(token)
        if not place:
            continue

        nearby = any(
            abs(index - mention["start"]) <= 4
            or abs(index - (mention["end"] - 1)) <= 4
            for mention in mentions
        )
        if not nearby:
            continue

        # Don't add a duplicate if this token is already part of a matched name.
        inside_match = any(
            mention["start"] <= index < mention["end"] for mention in mentions
        )
        if inside_match:
            continue

        mentions.append({
            "start": index,
            "end": index + 1,
            "matched": token.upper(),
            "candidates": [{"place": place, "population": 0}],
            "is_state_code": True,
        })

    mentions.sort(key=lambda mention: (mention["start"], mention["end"]))

    # Build local state and country clues from the mentions.
    state_clues = []
    country_clues = []

    for mention in mentions:
        for candidate in mention["candidates"]:
            place = candidate["place"]

            if place["type"] == "subdivision":
                state_clues.append((mention, place))

            elif place["type"] == "country":
                country_clues.append((mention, place))

    results = []

    for mention in mentions:
        candidates = mention["candidates"]
        city_candidates = [
            candidate for candidate in candidates
            if candidate["place"]["type"] == "city"
        ]

        # Non-city matches, such as countries and subdivisions, are retained.
        for candidate in candidates:
            place = candidate["place"]
            if place["type"] != "city":
                results.append({
                    "matched": mention["matched"],
                    **place,
                    "ambiguous": False,
                })

        if not city_candidates:
            continue

        # Use the nearest nearby subdivision or country as evidence.
        # Ignore clues from the mention itself.
        nearby_states = [
            (other, place, distance(mention, other))
            for other, place in state_clues
            if other is not mention and distance(mention, other) <= 6
        ]
        nearby_countries = [
            (other, place, distance(mention, other))
            for other, place in country_clues
            if other is not mention and distance(mention, other) <= 6
        ]

        state_evidence = []
        if nearby_states:
            nearest_distance = min(item[2] for item in nearby_states)
            state_evidence = [
                place for _, place, dist in nearby_states
                if dist == nearest_distance
            ]

        country_evidence = []
        if nearby_countries:
            nearest_distance = min(item[2] for item in nearby_countries)
            country_evidence = [
                place for _, place, dist in nearby_countries
                if dist == nearest_distance
            ]

        selected = city_candidates

        # Prefer city candidates in the nearby state when there is a match.
        if state_evidence:
            matching = [
                candidate for candidate in selected
                if any(
                    candidate["place"]["subdivision_code"]
                    == clue["subdivision_code"]
                    for clue in state_evidence
                )
            ]
            if matching:
                selected = matching

        # Then prefer candidates in the nearby country when possible.
        if country_evidence:
            matching = [
                candidate for candidate in selected
                if any(
                    candidate["place"]["country_code"]
                    == clue["country_code"]
                    for clue in country_evidence
                )
            ]
            if matching:
                selected = matching

        # Population is only a tie-breaker; contextual matches take priority.
        selected.sort(
            key=lambda candidate: (
                math.log1p(candidate["population"]),
                candidate["place"]["city"].casefold(),
            ),
            reverse=True,
        )

        has_context = bool(state_evidence or country_evidence)

        # Keep a few alternatives when context does not resolve a common name.
        if not has_context:
            selected = selected[:5]

        ambiguous = len(selected) > 1

        for candidate in selected:
            results.append({
                "matched": mention["matched"],
                **candidate["place"],
                "ambiguous": ambiguous,
            })

    return results


# Each nonblank input line is treated as one phrase. Emit one valid JSON array
# containing every line's result.
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue

    print(json.dumps(
        {"input": line, "locations": detect(line)},
        ensure_ascii=False,
        indent=2,
    ))


