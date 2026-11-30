#!/bin/bash
set -e
set -o pipefail

# Header reference (removed by filter-time.pl):
# 1-based columns: 1:ats,2:company,3:id,4:title,5:department,6:team,7:employmentType,8:location,9:isRemote,10:workplaceType,11:publishedAt,12:jobUrl,13:matched
# All -c/-tc/-dc/-rc args are 1-based; Perl scripts convert to 0-based internally.
#
# Usage:
#   ./bin/filter.sh < working/all-platforms.csv > working/eng.csv
#
# Flow:
#   stdin -> filter-time.pl -> csvgrep(location) -> tee TEMP_LOC -> filter-dep(col 5 Eng&Tech) -> stdout
#   TEMP_LOC -> filter-dep(col 5 empty) -> guess-dep.pl -> filter-dep(col 14 Eng&Tech) -> stdout
#
# Notes:
# - set -e: exit on any command failure. POSIX sh caveat: pipeline exit status is last command only
#   (no pipefail). Upstream failures inside a pipeline can be masked if last command exits 0.
# - Two top-level pipelines run sequentially (no backgrounding). stdout writes are not concurrent;
#   no line interleaving. Output is concatenated: branch 1 rows, then branch 2 rows.
# - Both branches emit headerless data rows (filter-time.pl strips header).
# - Only TEMP_LOC materialized because it feeds both branches; other stages stream through pipes.

# Path handling: script always lives at project_root/bin/filter.sh
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PROJECT_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

PERL_SCRIPT="${PROJECT_ROOT}/src/perl"
DATA_DIR="${PROJECT_ROOT}/data"
TEMP_DIR=$(mktemp -d -t filter.XXXXXX)

trap 'rm -rf "$TEMP_DIR"' EXIT

TEMP_LOC="$TEMP_DIR/location.csv"

# Branch 1: recent + location-matched rows already classified as Engineering & Technology (col 5).
# tee saves filtered location rows to TEMP_LOC for branch 2 while streaming forward.
"${PERL_SCRIPT}/filter-time.pl" -c 11 -d 180 \
  | "${PERL_SCRIPT}/filter-loc.pl" -c 8 -m 'germany|remote' \
  | tee "$TEMP_LOC" \
  | "${PERL_SCRIPT}/filter-dep.pl" -dep "${DATA_DIR}/departments.json" -g "Engineering & Technology" -c 5

# Branch 2: rows with empty or unknown department (col 5) from same location set -> AI guess -> Eng&Tech (col 14).
# Runs after branch 1 completes; reads TEMP_LOC, appends stdout after branch 1 output.
"${PERL_SCRIPT}/filter-dep.pl" -dep "${DATA_DIR}/departments.json" -g "" -c 5 < "$TEMP_LOC" \
  | "${PERL_SCRIPT}/guess-dep.pl" -url 'http://localhost:11434/api/chat' -m "qwen3.5:0.8b" -e "${DATA_DIR}/department-examples.json" -d "${DATA_DIR}/dep-defenition.json" -p "${DATA_DIR}/department-v2.md" -tc 4 -dc 5 -rc 6 \
  | "${PERL_SCRIPT}/filter-dep.pl" -dep "${DATA_DIR}/departments.json" -g "Engineering & Technology" -c 14
