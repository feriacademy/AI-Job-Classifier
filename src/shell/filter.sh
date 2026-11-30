#!/bin/sh
set -e

# Header reference (removed by filter-time.pl):
# 1-based columns: 1:ats,2:company,3:id,4:title,5:department,6:team,7:employmentType,8:location,9:isRemote,10:workplaceType,11:publishedAt,12:jobUrl,13:matched
# All -c/-tc/-dc/-rc args are 1-based; Perl scripts convert to 0-based internally.
#
# Usage:
#   filter.sh < working/all-platforms.csv > ../working/eng.csv
#
# Flow:
#   stdin -> filter-time.pl -> csvgrep(location) -> tee TEMP_LOC -> filterdep(col 5 Eng&Tech) -> stdout
#   TEMP_LOC -> filterdep(col 5 empty) -> guess-dep.pl -> filterdep(col 14 Eng&Tech) -> stdout
#
# Notes:
# - set -e: exit on any command failure. POSIX sh caveat: pipeline exit status is last command only
#   (no pipefail). Upstream failures inside a pipeline can be masked if last command exits 0.
# - Two top-level pipelines run sequentially (no backgrounding). stdout writes are not concurrent;
#   no line interleaving. Output is concatenated: branch 1 rows, then branch 2 rows.
# - Both branches emit headerless data rows (filter-time.pl strips header).
# - Only TEMP_LOC materialized because it feeds both branches; other stages stream through pipes.

TEMP_LOC="$(mktemp /tmp/filter-loc.XXXXXX.csv)"
trap 'rm -f "$TEMP_LOC"' EXIT

# Branch 1: recent + location-matched rows already classified as Engineering & Technology (col 5).
# tee saves filtered location rows to TEMP_LOC for branch 2 while streaming forward.
perl filter-time.pl -c 11 -d 90 \
  | csvgrep -c 8 -r '(?i)(Germany|Remote)|^$' \
  | tee "$TEMP_LOC" \
  | perl filterdep.pl -dep departments.json -g "Engineering & Technology" -c 5

# Branch 2: rows with empty or unknown department (col 5) from same location set -> AI guess -> Eng&Tech (col 14).
# Runs after branch 1 completes; reads TEMP_LOC, appends stdout after branch 1 output.
perl filterdep.pl -dep departments.json -g "" -c 5 < "$TEMP_LOC" \
  | perl guess-dep.pl -url 'http://localhost:11434/api/chat' -m "qwen3.5:0.8b" -e department-examples.json -d dep-defenition.json -p department-v2.md -tc 4 -dc 5 -rc 6 \
  | perl filterdep.pl -dep departments.json -g "Engineering & Technology" -c 14
