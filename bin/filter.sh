#!/bin/bash
set -e
set -o pipefail

# Usage: filter.sh [days] [location-regex] [department]
#   days            lookback window in days                (default: 180)
#   location-regex  case-insensitive regex on location     (default: 'germany|remote')
#   department      department group (display name or slug) (default: 'Engineering & Technology')
#
# Env overrides (for tests/CI):
#   DATA_DIR    path to data/    (default: <repo>/data)
#   OLLAMA_URL  Ollama endpoint  (default: http://localhost:11434/api/chat)

DAYS="${1:-180}"
LOCATION="${2:-germany|remote}"
DEPARTMENT="${3:-Engineering & Technology}"

# ---------------------------------------------------------------------------
# Path handling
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
# Validate inputs before spawning the pipeline
# ---------------------------------------------------------------------------
if ! [[ "$DAYS" =~ ^[0-9]+$ ]]; then
    echo "error: days must be a positive integer, got '$DAYS'" >&2
    exit 2
fi

if [ ! -d "$DATA_DIR" ]; then
    echo "error: DATA_DIR '$DATA_DIR' does not exist" >&2
    exit 2
fi
if [ ! -r "$DATA_DIR/departments.json" ]; then
    echo "error: missing $DATA_DIR/departments.json" >&2
    exit 2
fi

# Verify DEPARTMENT resolves to a real group in departments.json. We use the
# same `norm` the Perl scripts use (lowercase, non-alpha -> space, collapse,
# trim, space -> hyphen), so users can pass either form.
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
    echo "error: department '$DEPARTMENT' (slug '$DEP_SLUG') not found in $DATA_DIR/departments.json" >&2
    echo "available groups:" >&2
    perl -MJSON::PP -e '
        my $f = shift;
        open my $fh, "<:encoding(UTF-8)", $f or exit 2;
        local $/; my $d = decode_json(<$fh>);
        print "  - $_\n" for sort keys %$d;
    ' "$DATA_DIR/departments.json" >&2
    exit 2
fi

# ---------------------------------------------------------------------------
# Branch 1: recent + location-matched rows already classified as $DEPARTMENT.
# ---------------------------------------------------------------------------
"${PERL_SCRIPT}/filter-time.pl" -c 11 -d "$DAYS" \
  | "${PERL_SCRIPT}/filter-loc.pl" -c 8 -m "$LOCATION" \
  | tee "$TEMP_LOC" \
  | "${PERL_SCRIPT}/filter-dep.pl" -dep "$DATA_DIR/departments.json" -g "$DEPARTMENT" -c 5

# ---------------------------------------------------------------------------
# Branch 2: rows with empty/unknown department -> AI guess -> $DEPARTMENT (col 14).
# ---------------------------------------------------------------------------
"${PERL_SCRIPT}/filter-dep.pl" -dep "$DATA_DIR/departments.json" -g "" -c 5 < "$TEMP_LOC" \
  | "${PERL_SCRIPT}/guess-dep.pl" -url "$OLLAMA_URL" -m "qwen3.5:0.8b" \
      -e "$DATA_DIR/department-examples.json" \
      -d "$DATA_DIR/dep-defenition.json" \
      -p "$DATA_DIR/department-v2.md" \
      -tc 4 -dc 5 -rc 6 \
  | "${PERL_SCRIPT}/filter-dep.pl" -dep "$DATA_DIR/departments.json" -g "$DEPARTMENT" -c 14
