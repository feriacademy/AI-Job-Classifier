#!/bin/bash
# ---------------------------------------------------------------------------
# Usage:
#   filter.sh [--days=N] [--loc=REGEX] [--dep=GROUP] [--header]
#
#   --days=N      lookback window in days                (default: 90)
#   --loc=REGEX   case-insensitive regex on location     (default: germany)
#   --dep=GROUP   department group (display name or slug) (default: Engineering & Technology)
#   --header      drop the first input line (header)
#   --db=FILE     SQLite cache for LLM results      (default: none = no cache)
#
# Env overrides (for tests/CI):
#   DATA_DIR    path to data/    (default: <repo>/data)
#   OLLAMA_URL  Ollama endpoint  (default: http://localhost:11434/api/chat)
#
# Header reference (columns; 1-based; Perl scripts convert to 0-based):
#   1:ats 2:company 3:id 4:title 5:department 6:team 7:employmentType
#   8:location 9:isRemote 10:workplaceType 11:publishedAt 12:jobUrl 13:matched
# ---------------------------------------------------------------------------

set -e
set -o pipefail

DAYS=90
LOCATION='germany'
DEPARTMENT='Engineering & Technology'
HAS_HEADER=0
DB=''

for arg in "$@"; do
    case "$arg" in
        --days=*)   DAYS="${arg#*=}" ;;
        --loc=*)    LOCATION="${arg#*=}" ;;
        --dep=*)    DEPARTMENT="${arg#*=}" ;;
        --db=*)     DB="${arg#*=}" ;;
        --header)   HAS_HEADER=1 ;;
        -h|--help)
            sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "error: unknown argument '$arg' (try --help)" >&2
            exit 2
            ;;
    esac
done

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PROJECT_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

PYTHON_SCRIPT="${PROJECT_ROOT}/src/python"
DATA_DIR="${DATA_DIR:-${PROJECT_ROOT}/data}"
OLLAMA_URL="${OLLAMA_URL:-http://localhost:11434/api/chat}"
TEMP_DIR=$(mktemp -d -t filter.XXXXXX)
trap 'rm -rf "$TEMP_DIR"' EXIT
TEMP_LOC="$TEMP_DIR/location.csv"

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
if ! [[ "$DAYS" =~ ^[0-9]+$ ]]; then
    echo "error: --days must be a positive integer, got '$DAYS'" >&2
    exit 2
fi

python3 "${PYTHON_SCRIPT}/validate-dep.py" -dep "$DATA_DIR/departments.json" -g "$DEPARTMENT" || exit 2

# Build optional -h argument for filter-time.py
HEADER_ARG=()
[ "$HAS_HEADER" -eq 1 ] && HEADER_ARG=(-h)

DB_ARG=()
[ -n "$DB" ] && DB_ARG=(-db "$DB")
# ---------------------------------------------------------------------------
# Branch 1: recent + location-matched rows already in $DEPARTMENT (col 5).
# ---------------------------------------------------------------------------
python3 "${PYTHON_SCRIPT}/filter-time.py" -c 11 -d "$DAYS" "${HEADER_ARG[@]}" \
  | python3 "${PYTHON_SCRIPT}/parse-location.py" -c 8 -f "$DATA_DIR/wp-base-world-53.json" \
  | python3 "${PYTHON_SCRIPT}/filter-loc.py" -c 14 -m "$LOCATION" \
  | tee "$TEMP_LOC" \
  | python3 "${PYTHON_SCRIPT}/filter-dep.py" -dep "$DATA_DIR/departments.json" -g "$DEPARTMENT" -c 5

# ---------------------------------------------------------------------------
# Branch 2: recent + location-matched with empty/unknown department (col 5) -> AI guess -> $DEPARTMENT (col 14).
# ---------------------------------------------------------------------------
python3 "${PYTHON_SCRIPT}/filter-dep.py" -dep "$DATA_DIR/departments.json" -g "" -c 5 < "$TEMP_LOC" \
  | python3 "${PYTHON_SCRIPT}/guess-dep.py" -url "$OLLAMA_URL" -m "qwen3.5:0.8b" "${DB_ARG[@]}" \
      -e "$DATA_DIR/dep-examples-v1.json" \
      -d "$DATA_DIR/dep-defenition.json" \
      -p "$DATA_DIR/dep-prompt-v2.md" \
      -tc 4 -dc 5 -rc 6 \
  | python3 "${PYTHON_SCRIPT}/filter-dep.py" -dep "$DATA_DIR/departments.json" -g "$DEPARTMENT" -c 16

