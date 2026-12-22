#!/usr/bin/env bash
# tests/test_env.sh: tests for lib/env.sh, using a temp file in place of
# /etc/environment. No root needed. Usage: bash tests/test_env.sh

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
ENV_FILE="$TMP/environment"
source "$ROOT_DIR/lib/env.sh"

CONFIG='env:
  - key: APP_ENV
    value: production
  - key: APP_PORT
    value: "8080"'

echo "== Setting new variables =="
printf 'PATH="/usr/local/sbin:/usr/bin"\n' > "$ENV_FILE"
reset_run; load "$CONFIG"
apply_env > "$TMP/out" 2>&1
expect_eq  "2 changed"                 "$COUNT_CHANGED" "2"
expect_has "APP_ENV written"           "$(cat "$ENV_FILE")" 'APP_ENV="production"'
expect_has "APP_PORT written"          "$(cat "$ENV_FILE")" 'APP_PORT="8080"'
expect_has "existing PATH kept"        "$(cat "$ENV_FILE")" 'PATH="/usr/local/sbin:/usr/bin"'
expect_has "output says set"           "$(cat "$TMP/out")" 'env APP_ENV set to "production"'
expect_has "backup made"               "$(ls "$BACKUP_DIR")" "environment."

echo "== Idempotent =="
before=$(cat "$ENV_FILE")
reset_run; apply_env > /dev/null 2>&1
expect_eq "2 already correct"          "$COUNT_OK" "2"
expect_eq "file unchanged"             "$(cat "$ENV_FILE")" "$before"

echo "== Check =="
reset_run; check_envs
expect_eq "no drift"                   "$(drift_count)" "0"

echo "== Drift: changed, removed, duplicated =="
sed -i 's/^APP_ENV=.*/APP_ENV=staging/' "$ENV_FILE"
sed -i '/^APP_PORT=/d' "$ENV_FILE"
reset_run; check_envs
expect_eq  "2 drifted"                 "$(drift_count)" "2"
expect_eq  "changed value shown"       "${DRIFT_ACTUAL[0]}" '"staging"'
expect_eq  "missing shown as not set"  "${DRIFT_ACTUAL[1]}" "not set"

reset_run; apply_env > "$TMP/out" 2>&1
expect_has "change reported"           "$(cat "$TMP/out")" 'changed from "staging" to "production"'
reset_run; check_envs
expect_eq  "no drift after apply"      "$(drift_count)" "0"

echo 'APP_ENV="production"' >> "$ENV_FILE"
reset_run; check_envs
expect_has "duplicate is drift"        "${DRIFT_ACTUAL[0]}" "set 2 times"
reset_run; apply_env > "$TMP/out" 2>&1
expect_eq  "duplicates merged"         "$(grep -c '^APP_ENV=' "$ENV_FILE")" "1"
expect_has "merge reported"            "$(cat "$TMP/out")" "merged into one"

echo "== Quote styles are understood =="
printf "APP_ENV='production'\nAPP_PORT=8080\n" > "$ENV_FILE"
reset_run; check_envs
expect_eq "single quotes and bare value match" "$(drift_count)" "0"

echo "== Missing file is created =="
rm -f "$ENV_FILE"
reset_run; apply_env > /dev/null 2>&1
expect_eq "file created with 2 lines"  "$(grep -c . "$ENV_FILE")" "2"

echo "== Dry run =="
printf 'X=1\n' > "$ENV_FILE"
reset_run; DRY_RUN=1; apply_env > "$TMP/out" 2>&1
expect_eq  "file untouched"            "$(cat "$ENV_FILE")" "X=1"
expect_has "says would be"             "$(cat "$TMP/out")" "would be set"

echo "== Empty value =="
load $'env:\n  - key: EMPTY\n    value: ""'
reset_run; apply_env > /dev/null 2>&1
expect_has "empty value written"       "$(cat "$ENV_FILE")" 'EMPTY=""'
reset_run; check_envs
expect_eq  "empty value no drift"      "$(drift_count)" "0"

echo "== state: absent =="
printf 'KEEP=1\nOLD="x"\nOLD=y\n' > "$ENV_FILE"
load $'env:\n  - key: OLD\n    state: absent\n  - key: NEVER\n    state: absent'
reset_run; check_envs
expect_eq  "present var is drift"      "${DRIFT_STATUS[0]}:${DRIFT_EXPECTED[0]}" "DRIFT:not set"
expect_eq  "missing var ok"            "${DRIFT_STATUS[1]}" "OK"
reset_run; apply_env > "$TMP/out" 2>&1
expect_eq  "all OLD lines removed"     "$(cat "$ENV_FILE")" "KEEP=1"
expect_has "removal reported"          "$(cat "$TMP/out")" "env OLD removed"
reset_run; apply_env > /dev/null 2>&1
expect_eq  "second run nothing to do"  "$COUNT_OK" "2"

finish
