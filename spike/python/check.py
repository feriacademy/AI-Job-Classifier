import json
import re
import sys
import pycountry


def contains(text, name):
    # Treat hyphens and underscores like spaces, so slugs can match names.
    text = re.sub(r"[-_]+", " ", text)
    name = re.sub(r"[-_]+", " ", name)
    return re.search(rf"(?<!\w){re.escape(name)}(?!\w)", text, re.IGNORECASE)


countries = list(pycountry.countries)
subdivisions = list(pycountry.subdivisions)

for line in sys.stdin:
    print(line)
    text = line.strip()
    results = []
    subdivision_country_codes = set()

    for subdivision in subdivisions:
        if contains(text, subdivision.name):
            country = pycountry.countries.get(alpha_2=subdivision.country_code)
            if country:
                subdivision_country_codes.add(country.alpha_2)
                results.append({
                    "country": country.name,
                    "country_code": country.alpha_2,
                    "subdivision": subdivision.name,
                    "subdivision_code": subdivision.code
                })

    for country in countries:
        if country.alpha_2 not in subdivision_country_codes and contains(text, country.name):
            results.append({
                "country": country.name,
                "country_code": country.alpha_2,
                "subdivision": None,
                "subdivision_code": None
            })

    print(json.dumps(results, ensure_ascii=False, indent=2))


