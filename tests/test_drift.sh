#!/usr/bin/env bash
# tests/test_drift.sh: tests for the drift report in lib/drift.sh.
# Usage: bash tests/test_drift.sh

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
CONFIG_FILE="configs/config.yaml"

echo "== Counting =="
reset_run
drift_ok    "user:bob"      "present"
drift_found "user:alice"    "present, shell /bin/bash" "present, shell /bin/sh"
drift_found "package:htop"  "installed" "not installed"
expect_eq "3 records"  "${#DRIFT_RESOURCE[@]}" "3"
expect_eq "2 drifted"  "$(drift_count)" "2"
expect_eq "ok actual defaults to expected" "${DRIFT_ACTUAL[0]}" "present"

echo "== Report =="
drift_report "$TMP/report.txt" > "$TMP/out" 2>&1
out=$(cat "$TMP/out")
expect_has "title"                 "$out" "=== Configuration Drift Report"
expect_has "header row"            "$out" "RESOURCE"
expect_has "drift row"             "$out" "package:htop"
expect_has "totals"                "$out" "Total: 3 checked, 1 compliant, 2 drifted"
expect_has "details section"       "$out" "Drift details:"
expect_has "full actual in details" "$out" "actual:   present, shell /bin/sh"
expect_has "fix hint"              "$out" "sudo ./confman.sh apply configs/config.yaml"
expect_has "report file saved"     "$(cat "$TMP/report.txt")" "Total: 3 checked"
expect_not "no colour codes in file" "$(cat "$TMP/report.txt")" $'\e['

echo "== Long values are shortened in the table =="
reset_run
long="present, shell /bin/bash, home /home/someone, in groups developers,docker"
drift_found "user:someone" "$long" "absent"
drift_report "" > "$TMP/out" 2>&1
expect_has "row shortened with ..." "$(grep '^user:someone' "$TMP/out")" "..."
expect_has "details keep full text" "$(cat "$TMP/out")" "expected: $long"

echo "== Clean system =="
reset_run
drift_ok "env:APP_ENV" '"production"'
drift_report "" > "$TMP/out" 2>&1
expect_has "matches message"  "$(cat "$TMP/out")" "The system matches the configuration."
expect_not "no details"       "$(cat "$TMP/out")" "Drift details:"

echo "== Detail text (diffs) =="
reset_run
drift_found "file:/etc/motd" "content sha256:aaaa" "content sha256:bbbb" $'--- wanted\n+++ actual\n-hello\n+hacked'
drift_report "" > "$TMP/out" 2>&1
expect_has "detail printed under details" "$(cat "$TMP/out")" "        | +hacked"

echo "== JSON =="
reset_run
drift_ok    "user:bob" "present"
drift_found "env:APP_ENV" '"production"' '"staging"'
drift_found "file:/x" "content" "other" $'line1\n\tline2 \\ end'
drift_report "$TMP/r.json" json > /dev/null 2>&1
json=$(cat "$TMP/r.json")
expect_has "summary"               "$json" '"summary": { "checked": 3, "compliant": 1, "drifted": 2 }'
expect_has "quotes escaped"        "$json" '"expected": "\"production\""'
expect_has "new line and tab escaped" "$json" '"detail": "line1\n\tline2 \\ end"'
if command -v python3 >/dev/null 2>&1 && python3 -c 'print(1)' >/dev/null 2>&1; then
    if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$TMP/r.json" 2>/dev/null; then
        pass "JSON parses"
    else
        fail "JSON parses" "python3 could not parse it"
    fi
elif command -v python >/dev/null 2>&1 && python -c 'print(1)' >/dev/null 2>&1; then
    if python -c 'import json,sys; json.load(open(sys.argv[1]))' "$TMP/r.json" 2>/dev/null; then
        pass "JSON parses"
    else
        fail "JSON parses" "python could not parse it"
    fi
else
    skip "JSON parses" "no python to check with"
fi
reset_run
drift_report "$TMP/empty.json" json > /dev/null 2>&1
expect_has "empty list is valid"   "$(cat "$TMP/empty.json")" '"resources": []'

echo "== HTML =="
reset_run
drift_ok    "user:bob" "present"
drift_found "file:/x" "a<b>&c" "other" "-old"
drift_report "$TMP/r.html" html > /dev/null 2>&1
html=$(cat "$TMP/r.html")
expect_has "is an HTML page"       "$html" "<!DOCTYPE html>"
expect_has "html escaped"          "$html" "a&lt;b&gt;&amp;c"
expect_has "drift row marked"      "$html" '<tr class="DRIFT">'
expect_has "detail in pre"         "$html" "<pre>-old</pre>"
expect_has "drift count card"      "$html" "<b>1</b>drifted"

echo "== Quiet mode =="
reset_run
drift_ok    "user:bob" "present"
drift_found "env:A" '"1"' '"2"'
QUIET=1 drift_report "" > "$TMP/out" 2>&1
expect_has "one summary line"      "$(cat "$TMP/out")" "2 checked, 1 drifted"
expect_has "drifted item listed"   "$(cat "$TMP/out")" "DRIFT env:A"
expect_not "no table"              "$(cat "$TMP/out")" "RESOURCE"

finish
