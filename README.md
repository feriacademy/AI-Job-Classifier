# AI Job Classifier

Filters a CSV of job listings by recency, location, and department. Rows with
missing/unknown departments are classified by a local Ollama LLM; location
eligibility is resolved deterministically from a dictionary of regions and
countries. LLM results are cached in SQLite so reruns are cheap.

### example 
- **"Find Recent Engineering & Technology jobs in Germany"**

## Use cases

- **Triage an unfiltered scrape** — input is a flat 13-column CSV (header
  optional); output is a filtered, department-classified, location-eligible subset.
- **Re-runs are cheap** — with `--db`, every LLM classification is cached.
  Re-running on overlapping data skips the model for rows already seen.
- **Any department** — pass `--dep='Product & Design'`,
  `--dep='Sales, GTM & Partnerships'`, etc. (display name or slug both work).
- **Any location** — `--loc` accepts a regex matched against the *normalized*
  location slug (`germany`, `berlin`, `united-states`, …), not the raw field.

## Input format

13-column CSV. Header optional (recommended). Columns, 1-based:

```
1 ats  2 company  3 id  4 title  5 department  6 team  7 employmentType
8 location  9 isRemote  10 workplaceType  11 publishedAt  12 jobUrl  13 matched
```

`department` may be empty — those rows go through the LLM.
`location` may be empty — those rows are still eligible (the "empty location
is kept" rule survives the location parser).

## Usage

```bash
bin/filter.sh [--days=N] [--loc=REGEX] [--dep=GROUP] [--header] [--db=FILE] \
  < input.csv > output.csv
```

| Option | Default | Meaning |
|---|---|---|
| `--days=N` | `90` | Keep rows published within N days |
| `--loc=REGEX` | `germany` | Case-insensitive regex on the normalized location slug |
| `--dep=GROUP` | `Engineering & Technology` | Target department (display name or slug) |
| `--header` | off | Drop the first input line |
| `--db=FILE` | none | SQLite cache for LLM results; omit to run cacheless |

Env overrides (CI/test): `DATA_DIR`, `OLLAMA_URL`.

## Examples

```bash
# Default: recent Engineering jobs in Germany (last 90 days)
bin/filter.sh --header < working/all-platforms.csv > working/eng.csv

# Narrow window, Berlin or Munich, cache enabled
bin/filter.sh --header --days=30 --loc='germany|berlin|munich' \
  --dep='Engineering & Technology' --db=~/.cache/jobs.db \
  < all.csv > eng-recent.csv

# Different department
bin/filter.sh --header --dep='Product & Design' < all.csv > design.csv

# Sales roles open to Germany or Remote
bin/filter.sh --header --days=60 --loc='germany|world' \
  --dep='Sales, GTM & Partnerships' < all.csv > sales.csv

# Broad sweep — every location, six months back
bin/filter.sh --header --days=180 --loc='.' --dep='Engineering & Technology' \
  < all.csv > eng-all.csv

# Empty location only? Set --loc to a value that can never match:
bin/filter.sh --header --loc='^\b$' < all.csv > unlocated.csv
```

`--loc='.'` matches everything — useful when you want recency + department
filtering but no location constraint.

## Output

Two output shapes, emitted in this order:

- **Branch 1 — 15 columns** — rows whose `department` already matched a member
  of the target group (fast path, no LLM). 13 input columns + 2 appended by
  `parse-location.pl` (`location slug`, `arrangement`).
- **Branch 2 — 17 columns** — rows whose `department` was empty/unknown, sent
  through the LLM. Branch 1 shape + 2 more appended by `guess-dep.pl`
  (`group slug`, `reason`).

| Col | Source | Meaning |
|---|---|---|
| 1–13 | input | unchanged |
| 14 | `parse-location.pl` | location slug (`germany`, `germany:berlin`, `united-states`, …) |
| 15 | `parse-location.pl` | arrangement (`onsite`, `hybrid`, `remote`, …) |
| 16 | `guess-dep.pl` (branch 2 only) | classified department slug |
| 17 | `guess-dep.pl` (branch 2 only) | model's reasoning |

Branch 1 rows are emitted first, then branch 2.

## Requirements

- Perl 5 with `Text::CSV_XS`, `JSON::PP`, `DateTime`,
  `DateTime::Format::ISO8601`, `LWP::UserAgent`, `DBI`, `DBD::SQLite`,
  `Digest::SHA`, `HTTP::Daemon` (tests only).
- Ollama running locally at `http://localhost:11434` with the target model
  (`qwen3.5:0.8b` by default).
- `data/departments.json` — group → list of member department names.
- `data/dep-defenition.json` — group → description (used in the LLM prompt).
- `data/dep-examples-v1.json` — few-shot examples for the department LLM.
- `data/dep-prompt-v2.md` — system prompt for the department LLM.
- `data/wp-base-world-53.json` — slug dictionary used by `parse-location.pl`
  (country / city / region names → slugs).

## How it works

```
stdin
  └─ filter-time.pl          recent rows
     └─ parse-location.pl    append location slug + arrangement (cols 14, 15)
        └─ filter-loc.pl     match --loc against col 14
           └─ tee (temp file) ──┬─ branch 1: filter-dep.pl → stdout (15 cols)
                                │
                                └─ branch 2: filter-dep.pl (empty/unknown dept)
                                    → guess-dep.pl (LLM + cache)
                                    → filter-dep.pl (target dept)
                                    → stdout (17 cols)
```

`parse-location.pl` is deterministic: it maps the raw `location` field through
`wp-base-world-53.json` and never calls an LLM. This keeps the location filter cheap
and reproducible. Department classification is the only LLM stage.

## Cache

`--db=~/.cache/jobs.db` enables persistent LLM caching. On a crash, restart
the same command — every previously classified row hits the cache instantly,
so you resume at the failure point. Change the model, prompt, or examples and
a fresh namespace is used automatically; old results never collide. Delete
the DB to invalidate everything.

The cache stores department classifications only (`guess-dep.pl`). Location
parsing is dictionary-driven and does not need caching.

Inspect the cache:

```bash
sqlite3 ~/.cache/jobs.db 'SELECT namespace, model, prompt_path, created_at FROM namespaces'
sqlite3 ~/.cache/jobs.db 'SELECT COUNT(*) FROM cache_dep'
```

## Tests

```bash
prove -v tests/perl/unit/ tests/perl/e2e/
```

The e2e tests run the full pipeline against a mock Ollama — no real model
required, no network beyond loopback.

