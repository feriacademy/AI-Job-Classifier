# AI Job Classifier

Filters a CSV of job listings by recency, location, and department. Rows with missing/unknown departments are classified by a local Ollama LLM and cached in SQLite for reuse.

## Use cases

- **"Give me recent Engineering & Technology jobs in Germany or Remote"** — the primary use case.
- **Triage an unfiltered scrape** — input is a flat 13-column CSV (header optional); output is a filtered, department-classified subset ready for review.
- **Re-runs are cheap** — with `--db`, every LLM classification is cached. Re-running on overlapping data skips the model for rows already seen.
- **Any department** — not just Engineering. Pass `--dep='Product & Design'`, `--dep='Sales, GTM & Partnerships'`, etc. (display name or slug both work).

## Input format

13-column CSV. Header optional (recommended). Columns, 1-based:

```
1 ats  2 company  3 id  4 title  5 department  6 team  7 employmentType
8 location  9 isRemote  10 workplaceType  11 publishedAt  12 jobUrl  13 matched
```

`department` may be empty — those rows go through the LLM.

## Usage

```bash
bin/filter.sh [--days=N] [--loc=REGEX] [--dep=GROUP] [--header] [--db=FILE] < input.csv > output.csv
```

| Option | Default | Meaning |
|---|---|---|
| `--days=N` | `180` | Keep rows published within N days |
| `--loc=REGEX` | `germany\|remote` | Case-insensitive regex on `location`; empty location is kept |
| `--dep=GROUP` | `Engineering & Technology` | Target department (display name or slug) |
| `--header` | off | Drop the first input line |
| `--db=FILE` | none | SQLite cache for LLM results; omit to run cacheless |

Env overrides (CI/test): `DATA_DIR`, `OLLAMA_URL`.

## Examples

```bash
# Recent Engineering jobs in Germany or Remote, drop header
bin/filter.sh --header < working/all-platforms.csv > working/eng.csv

# Narrow window, specific locations, cache enabled
bin/filter.sh --header --days=30 --loc='germany|berlin|munich' \
  --dep='Engineering & Technology' --db=~/.cache/jobs.db \
  < all.csv > eng-recent.csv

# Different department
bin/filter.sh --header --dep='Product & Design' < all.csv > design.csv
```

## Output

Each output row is one of two shapes:

- **13 columns** — matched directly on the input's `department` field (fast path, no LLM).
- **15 columns** — matched via LLM; columns **14** = classified group slug, **15** = model's reasoning. Same 13 columns plus the two appended.

Branch 1 rows are emitted first, then branch 2.

## Requirements

- Perl 5 with `Text::CSV_XS`, `JSON::PP`, `DateTime`, `DateTime::Format::ISO8601`, `LWP::UserAgent`, `DBI`, `DBD::SQLite`, `Digest::SHA`, `HTTP::Daemon` (tests only).
- Ollama running locally at `http://localhost:11434` with the target model (`qwen3.5:0.8b` by default).
- `data/departments.json` — group → list of member department names.
- `data/dep-defenition.json` — group → description (used in the LLM prompt).
- `data/department-examples.json` — few-shot examples for the LLM.
- `data/department-v2.md` — system prompt.

## How it works

```
stdin
  ├─ filter-time.pl     recent rows
  ├─ filter-loc.pl      location match
  ├─ tee (temp file)    ──┬─ branch 1: filter-dep.pl → stdout (13 cols)
                          │
                          └─ branch 2: filter-dep.pl (unknown dept)
                              → guess-dep.pl (LLM + cache)
                              → filter-dep.pl (target dept)
                              → stdout (15 cols)
```

## Cache

`--db=~/.cache/jobs.db` enables persistent LLM caching. On a crash, restart the same command — every previously classified row hits the cache instantly, so you resume at the failure point. Change the model, prompt, or examples and a fresh namespace is used automatically; old results never collide. Delete the DB to invalidate everything.

## Tests

```bash
prove -v tests/perl/unit/ tests/perl/e2e/
```
