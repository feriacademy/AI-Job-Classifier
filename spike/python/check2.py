import json
import re
import sys
import unicodedata

import geonamescache
import pycountry


def words(text):
    text = unicodedata.normalize("NFKD", text)
    text = text.encode("ascii", "ignore").decode("ascii")
    return re.findall(r"[a-z0-9]+", text.casefold())


# Each phrase maps to one or more possible places.
aliases = {}
us_state_codes = {}

def add(alias, place, population=0):
    phrase = tuple(words(alias))
    if not phrase:
        return

    # Ignore tiny city aliases such as "LA"; they match too often.
    if place["type"] == "city" and len("".join(phrase)) < 3:
        return

    key = json.dumps(place, sort_keys=True)
    aliases.setdefault(phrase, {})[key] = (place, population)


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

# Common country aliases not consistently listed as canonical names.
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

# ISO-listed subdivisions, such as states and provinces.
for sub in pycountry.subdivisions:
    country = pycountry.countries.get(alpha_2=sub.country_code)
    if country:
        add(sub.name, {
            "type": "subdivision",
            "country": country.name,
            "country_code": sub.country_code,
            "subdivision": sub.name,
            "subdivision_code": sub.code,
            "city": None,
        })

# U.S. states and postal abbreviations.
gc = geonamescache.GeonamesCache(min_city_population=5000)
states = gc.get_us_states()

for code, state in states.items():
    sub = pycountry.subdivisions.get(code=f"US-{code}")
    place = {
        "type": "subdivision",
        "country": "United States",
        "country_code": "US",
        "subdivision": state["name"],
        "subdivision_code": sub.code if sub else f"US-{code}",
        "city": None,
    }
    add(state["name"], place)
    us_state_codes[code.casefold()] = place

# Cities and their alternate names.
countries = gc.get_countries()

for city in gc.get_cities().values():
    country_code = city["countrycode"]
    country = countries.get(country_code)
    if not country:
        continue

    admin1 = city.get("admin1code", "")
    sub = pycountry.subdivisions.get(code=f"{country_code}-{admin1}")

    place = {
        "type": "city",
        "country": country["name"],
        "country_code": country_code,
        "subdivision": sub.name if sub else None,
        "subdivision_code": sub.code if sub else None,
        "city": city["name"],
    }

    add(city["name"], place, city.get("population", 0))
    for alternate in city.get("alternatenames", []):
        add(alternate, place, city.get("population", 0))


max_phrase_words = max(map(len, aliases))


def detect(line):
    tokens = words(line)
    found = {}
    matched_spans = []
    i = 0

    # Match the longest known phrase first. This avoids matching "York"
    # inside "New York" or "South" inside "South Korea".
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
        matched = " ".join(phrase)
        matched_spans.append((i, i + size))

        candidates = list(aliases[phrase].values())
        noncities = [place for place, _ in candidates if place["type"] != "city"]
        cities = sorted(
            (item for item in candidates if item[0]["type"] == "city"),
            key=lambda item: item[1],
            reverse=True,
        )[:5]  # Keep the five most populous candidates for common city names.

        for place in noncities + [place for place, _ in cities]:
            key = json.dumps(place, sort_keys=True)
            found.setdefault(key, {"matched": matched, **place})

        i += size

    # Treat a trailing U.S. state abbreviation as a state only when the
    # line also contains another recognized location (e.g. "Austin TX").
    if tokens and tokens[-1] in us_state_codes:
        if any(end <= len(tokens) - 1 for _, end in matched_spans):
            place = us_state_codes[tokens[-1]]
            key = json.dumps(place, sort_keys=True)
            found.setdefault(key, {"matched": tokens[-1].upper(), **place})

    return list(found.values())


for line in sys.stdin:
    print(line)
    print(json.dumps(detect(line.strip()), ensure_ascii=False, indent=2))

