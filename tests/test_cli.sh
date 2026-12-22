#!/usr/bin/env bash
# tests/test_cli.sh: runs the real confman.sh from start to finish.
#
# A fake 'id' in a temp folder pretends we are root, and the config only
# uses env and files pointed at temp paths, so nothing outside the temp
# folder changes. Covers the commands, options, exit codes, report formats,
# --quiet and schedule/unschedule. Usage: bash tests/test_cli.sh

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

# Fake root, and keep everything inside $TMP.
mkdir -p "$TMP/bin"
printf '#!/bin/sh\n[ "$1" = "-u" ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n' > "$TMP/bin/id"
chmod +x "$TMP/bin/id"
export PATH="$TMP/bin:$PATH"
export ENV_FILE="$TMP/environment" BACKUP_DIR="$TMP/backups" CRON_DIR="$TMP/cron.d"
export CONFMAN_NO_SYSLOG=1

CM="$ROOT_DIR/confman.sh"
CFG="$TMP/site.yaml"
cat > "$CFG" <<EOF
env:
  - key: APP_ENV
    value: production
files:
  - path: $TMP/etc/motd
    content: "Welcome\nmanaged by confman"
  - path: $TMP/etc/app.conf
    line: "max_connections=100"
EOF

OUT="" RC=0
cm() { OUT=$(bash "$CM" "$@" 2>&1); RC=$?; }

echo "== Basic commands =="
cm --version;                         expect_has "version"            "$OUT" "confman 2."
cm --help;                            expect_has "help lists schedule" "$OUT" "schedule"
cm validate "$CFG";                   expect_eq  "validate exit 0"    "$RC" "0"
cm validate "$ROOT_DIR/configs/broken.yaml"; expect_eq "broken exit 2" "$RC" "2"
cm frobnicate "$CFG";                 expect_eq  "unknown command 2"  "$RC" "2"
cm check "$CFG" --format pdf;         expect_has "bad format refused" "$OUT" "Unknown report format 'pdf'"
cm check "$CFG" --only nope;          expect_eq  "bad --only exit 2"  "$RC" "2"
cm schedule "$CFG" --every 0;         expect_eq  "bad --every exit 2" "$RC" "2"

echo "== Apply, idempotency, check =="
cm apply "$CFG" --dry-run
expect_eq  "dry run exit 0"            "$RC" "0"
expect_eq  "dry run made nothing"      "$([[ -e "$TMP/etc/motd" ]] && echo yes || echo no)" "no"
cm apply "$CFG"
expect_eq  "apply exit 0"              "$RC" "0"
expect_has "3 changed"                 "$OUT" "0 already correct, 3 changed, 0 failed"
cm apply "$CFG"
expect_has "idempotent"                "$OUT" "3 already correct, 0 changed, 0 failed"
cm check "$CFG" --no-report
expect_eq  "check exit 0"              "$RC" "0"

echo "== Drift and reports =="
echo "hacked" > "$TMP/etc/motd"
cm check "$CFG" --output "$TMP/report.txt"
expect_eq  "drift exit 1"              "$RC" "1"
expect_has "diff shown"                "$OUT" "| +hacked"
expect_has "text report saved"         "$(cat "$TMP/report.txt")" "1 drifted"
cm check "$CFG" --format html --output "$TMP/report.html"
expect_has "html report saved"         "$(cat "$TMP/report.html")" "<!DOCTYPE html>"
cm check "$CFG" --format json --output -
expect_eq  "json to stdout exit 1"     "$RC" "1"
expect_eq  "stdout is only JSON"       "${OUT:0:1}" "{"
expect_has "json summary"              "$OUT" '"drifted": 1'
cm check "$CFG" --quiet --no-report
expect_has "quiet: one line"           "$OUT" "3 checked, 1 drifted"
expect_not "quiet: no table"           "$OUT" "RESOURCE"
cm check "$CFG" --only env --no-report
expect_eq  "--only env sees no drift"  "$RC" "0"
cm apply "$CFG" --quiet
expect_eq  "quiet apply exit 0"        "$RC" "0"
expect_eq  "quiet apply output"        "$OUT" "confman apply $CFG: 2 already correct, 1 changed, 0 failed"

echo "== state: absent through the CLI =="
cat > "$TMP/remove.yaml" <<EOF
env:
  - key: APP_ENV
    state: absent
files:
  - path: $TMP/etc/app.conf
    state: absent
EOF
cm apply "$TMP/remove.yaml"
expect_has "2 removed"                 "$OUT" "0 already correct, 2 changed"
expect_eq  "file gone"                 "$([[ -e "$TMP/etc/app.conf" ]] && echo yes || echo no)" "no"
cm check "$TMP/remove.yaml" --no-report
expect_eq  "absent check clean"        "$RC" "0"

echo "== schedule / unschedule =="
cm schedule "$CFG" --every 15
expect_eq  "schedule exit 0"           "$RC" "0"
JOB="$CRON_DIR/confman-site"
expect_eq  "cron file made"            "$([[ -f "$JOB" ]] && echo yes || echo no)" "yes"
expect_has "every 15 minutes"          "$(cat "$JOB")" "*/15 * * * * root bash"
expect_has "runs check quietly"        "$(cat "$JOB")" "check $CFG --quiet"
cm schedule "$CFG" --every 120 --fix
expect_has "2-hourly"                  "$(cat "$JOB")" "0 */2 * * * root"
expect_has "--fix runs apply"          "$(cat "$JOB")" " apply $CFG --quiet"
expect_has "--fix warned"              "$OUT" "repaired automatically"
cm schedule "$CFG" --every 90
expect_eq  "90 minutes refused"        "$RC" "2"
cm unschedule "$CFG"
expect_eq  "cron file removed"         "$([[ -e "$JOB" ]] && echo yes || echo no)" "no"
cm unschedule
expect_has "nothing left"              "$OUT" "no confman cron jobs to remove"

finish
