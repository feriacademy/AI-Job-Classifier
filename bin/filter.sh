#!/bin/bash
# ---------------------------------------------------------------------------
# Usage:
#   filter.sh [--days=N] [--loc=REGEX] [--dep=GROUP] [--header]
#
#   --days=N      lookback window in days                (default: 180)
#   --loc=REGEX   case-insensitive regex on location     (default: germany|remote)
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

DAYS=180
LOCATION='germany|remote'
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

PERL_SCRIPT="${PROJECT_ROOT}/src/perl"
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

if [ ! -r "$DATA_DIR/departments.json" ]; then
    echo "error: missing $DATA_DIR/departments.json" >&2
    exit 2
fi

# DEPARTMENT must resolve to a real group. Same `norm` rule as the Perl
# scripts: lowercase, non-alpha -> space, collapse, trim, space -> hyphen.
DEP_SLUG=$(printf '%s' "$DEPARTMENT" \
    | tr '[:upper:]' '[:lower:]' \
    | sed -e 's/[^a-z ]/ /g' -e 's/  */ /g' -e 's/^ //' -e 's/ $//' -e 's/ /-/g')

if ! perl -MJSON::PP -e '
    my $f = shift;
    open my $fh, "<:encoding(UTF-8)", $f or exit 2;
    local $/; my $d = decode_json(<$fh>);
    my $slug = shift;
    for my $k (keys %$d) {
        my $n = lc $k;
        $n =~ s/[^a-z ]/ /g;
        $n =~ s/^ +| +$//g;
        $n =~ s/ +/ /g;
        $n =~ s/ /-/g;
        exit 0 if $n eq $slug;
    }
    exit 1;
' "$DATA_DIR/departments.json" "$DEP_SLUG"; then
    echo "error: --dep '$DEPARTMENT' (slug '$DEP_SLUG') not found in $DATA_DIR/departments.json" >&2
    echo "available groups:" >&2
    perl -MJSON::PP -e '
        my $f = shift;
        open my $fh, "<:encoding(UTF-8)", $f or exit 2;
        local $/; my $d = decode_json(<$fh>);
        print "  - $_\n" for sort keys %$d;
    ' "$DATA_DIR/departments.json" >&2
    exit 2
fi

# Build optional -h argument for filter-time.pl
HEADER_ARG=()
[ "$HAS_HEADER" -eq 1 ] && HEADER_ARG=(-h)

DB_ARG=()
[ -n "$DB" ] && DB_ARG=(-db "$DB")
# ---------------------------------------------------------------------------
# Branch 1: recent + location-matched rows already in $DEPARTMENT (col 5).
# ---------------------------------------------------------------------------
"${PERL_SCRIPT}/filter-time.pl" -c 11 -d "$DAYS" "${HEADER_ARG[@]}" \
  | "${PERL_SCRIPT}/filter-loc.pl" -c 8 -m "$LOCATION" \
  | tee "$TEMP_LOC" \
  | "${PERL_SCRIPT}/filter-dep.pl" -dep "$DATA_DIR/departments.json" -g "$DEPARTMENT" -c 5

# ---------------------------------------------------------------------------
# Branch 2: recent + location-matched with empty/unknown department (col 5) -> AI guess -> $DEPARTMENT (col 14).
# ---------------------------------------------------------------------------
"${PERL_SCRIPT}/filter-dep.pl" -dep "$DATA_DIR/departments.json" -g "" -c 5 < "$TEMP_LOC" \
  | "${PERL_SCRIPT}/guess-dep.pl" -url "$OLLAMA_URL" -m "qwen3.5:0.8b" "${DB_ARG[@]}" \
      -e "$DATA_DIR/department-examples.json" \
      -d "$DATA_DIR/dep-defenition.json" \
      -p "$DATA_DIR/department-v2.md" \
      -tc 4 -dc 5 -rc 6 \
  | "${PERL_SCRIPT}/filter-dep.pl" -dep "$DATA_DIR/departments.json" -g "$DEPARTMENT" -c 14

