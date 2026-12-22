#!/usr/bin/env bash
# tests/helpers.sh: shared setup for the unit tests. Source it first.
# Loads the libraries, makes a temp folder and gives simple assertions.

set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[1]}")" && pwd)"
ROOT_DIR="$(dirname "$TEST_DIR")"
EXIT_CONFIG=2
export NO_COLOR=1

source "$ROOT_DIR/lib/logger.sh"
source "$ROOT_DIR/lib/parser.sh"
source "$ROOT_DIR/lib/common.sh"
source "$ROOT_DIR/lib/drift.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BACKUP_DIR="$TMP/backups"
PASS=0
FAIL=0
SKIP=0

pass() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        %s\n' "$1" "$2"; }
skip() { SKIP=$((SKIP + 1)); printf '  SKIP  %s (%s)\n' "$1" "$2"; }
expect_eq()  { if [[ "$2" == "$3" ]];   then pass "$1"; else fail "$1" "expected '$3', got '$2'"; fi; }
expect_has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "expected to contain '$3', got '$2'"; fi; }
expect_not() { if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "did not expect '$3' in '$2'"; fi; }

# load CONFIG_TEXT: parse and validate a config given as text.
load() {
    printf '%s\n' "$1" > "$TMP/c.yaml"
    if ! { parse_config "$TMP/c.yaml" && validate_config; }; then
        echo "bad test config: ${CFG_ERRORS[*]}"
        exit 1
    fi
}

# reset_run: clear counters and drift records between runs.
reset_run() {
    COUNT_OK=0 COUNT_CHANGED=0 COUNT_FAILED=0
    DRIFT_RESOURCE=() DRIFT_EXPECTED=() DRIFT_ACTUAL=() DRIFT_STATUS=() DRIFT_DETAIL=()
    CHANGED_PATHS=()
    DRY_RUN=0
}

# finish: print the totals and exit non-zero if anything failed.
finish() {
    echo
    echo "Passed: $PASS  Failed: $FAIL  Skipped: $SKIP"
    [[ "$FAIL" -eq 0 ]]
}
