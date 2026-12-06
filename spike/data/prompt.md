create a json file of countries and their states or provinces. place each of slugs listed in provided file in appropriate category.
- put the slugs under country or state that best match the slug.
- each slug must be listed at most one time.
- you should not put the slug under tha parent node that is not represented by slug. (incorrect geographic location)
- a slug that mentions places that are not nested into a single containment chain should not be used at all. (multiple geographic location e.g. two sibling countries/states/cities)
- if unsure put the slug under unidentified.
- change character to lowercase ascii, replace spaces with single dash '-' character.

output format:
```
{
  "united-states": {
    "california": {
      "slugs": [
        "san-francisco",
        "los-angeles"
      ]
    },
    "new-york": {
      "slugs": [
        "buffalo",
        "rochester"
      ]
    },
    "slugs": [
      "united-states"
    ]
  },
  "united-kingdom": {
    "england": {
      "slugs": [
        "london-united-kingdom",
        "manchester",
        "birmingham"
      ]
    },
    "scotland": {
      "slugs": [
        "edinburgh"
      ]
    },
    "slugs": [
      "united-kingdom",
      "remote-uk"
    ]
  }
}
```

