#!/usr/bin/env bash
# tests/test_files.sh: tests for lib/files.sh, on real files in a temp folder.
# chown is replaced by a function (changing owners needs root). Mode tests
# are skipped where chmod has no effect (e.g. Git Bash on Windows).
# Usage: bash tests/test_files.sh

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
source "$ROOT_DIR/lib/files.sh"

D="$TMP/etc"
mkdir -p "$D"
CMDS="$TMP/cmds"
: > "$CMDS"
chown() { echo "chown $*" >> "$CMDS"; }
ME=$(stat -c '%U' "$TMP")

# Does chmod really change modes here?
touch "$TMP/modetest"; command chmod 600 "$TMP/modetest"
MODES_WORK=0
[[ "$(stat -c '%a' "$TMP/modetest")" == "600" ]] && MODES_WORK=1

echo "== Content: create, idempotent, drift, fix =="
reset_run
load "files:
  - path: $D/motd
    content: \"Hello\\nWorld\""
apply_files > "$TMP/out" 2>&1
expect_eq  "file created"              "$COUNT_CHANGED" "1"
expect_eq  "\\n becomes a new line"     "$(cat "$D/motd")" $'Hello\nWorld'
expect_has "reported as created"       "$(cat "$TMP/out")" "created with content"
reset_run; apply_files > /dev/null 2>&1
expect_eq  "second apply ok"           "$COUNT_OK/$COUNT_CHANGED" "1/0"
reset_run; check_files
expect_eq  "no drift"                  "$(drift_count)" "0"
echo "hacked" > "$D/motd"
reset_run; check_files
expect_eq  "edit is drift"             "$(drift_count)" "1"
expect_has "expected shows sha"        "${DRIFT_EXPECTED[0]}" "content sha256:"
reset_run; apply_files > "$TMP/out" 2>&1
expect_eq  "content restored"          "$(cat "$D/motd")" $'Hello\nWorld'
expect_has "backup of hacked file"     "$(cat "$BACKUP_DIR"/*motd* 2>/dev/null)" "hacked"
expect_has "reported as replaced"      "$(cat "$TMP/out")" "content replaced"
MB="$BACKUP_DIR/$(backup_name "$D/motd")"
expect_eq  "created file is marked"    "$([[ -e "$MB.created" ]] && echo yes)" "yes"
expect_eq  "no .orig for created file" "$([[ -e "$MB.orig" ]] && echo yes || echo no)" "no"

echo "== Line: append once, keep the rest =="
printf 'first=1\nsecond=2' > "$D/app.conf"          # no final new line
reset_run
load "files:
  - path: $D/app.conf
    line: \"max_connections=100\""
apply_files > /dev/null 2>&1
expect_eq  "line appended on its own line" "$(cat "$D/app.conf")" $'first=1\nsecond=2\nmax_connections=100'
reset_run; apply_files > /dev/null 2>&1
expect_eq  "not added twice"           "$(grep -c max_connections "$D/app.conf")" "1"
reset_run; check_files
expect_eq  "no drift"                  "$(drift_count)" "0"
sed -i '/max_connections/d' "$D/app.conf"
reset_run; check_files
expect_has "removed line is drift"     "${DRIFT_ACTUAL[0]}" "line missing"

AB="$BACKUP_DIR/$(backup_name "$D/app.conf")"
expect_eq  ".orig keeps the original"  "$(cat "$AB.orig")" $'first=1\nsecond=2'

echo "== Line: creates missing file and folders =="
reset_run
load "files:
  - path: $D/new/dir/x.conf
    line: \"a=b\""
apply_files > /dev/null 2>&1
expect_eq  "created with the line"     "$(cat "$D/new/dir/x.conf")" "a=b"

echo "== Mode =="
if [[ "$MODES_WORK" -eq 1 ]]; then
    printf 'x\n' > "$D/secret"; command chmod 644 "$D/secret"
    reset_run
    load "files:
  - path: $D/secret
    mode: 0600"
    reset_run; check_files
    expect_eq  "wrong mode is drift"   "$(drift_count)" "1"
    reset_run; apply_files > "$TMP/out" 2>&1
    expect_eq  "mode fixed"            "$(stat -c '%a' "$D/secret")" "600"
    expect_has "mode change reported"  "$(cat "$TMP/out")" "mode 644 -> 0600"
    reset_run; check_files
    expect_eq  "0600 equals 600"       "$(drift_count)" "0"
else
    skip "mode tests" "chmod has no effect on this file system"
fi

echo "== Owner =="
printf 'x\n' > "$D/owned"
reset_run
load "files:
  - path: $D/owned
    owner: $ME"
reset_run; check_files
expect_eq  "current owner matches"     "$(drift_count)" "0"
load "files:
  - path: $D/owned
    owner: nobody"
reset_run; check_files
expect_eq  "other owner is drift"      "$(drift_count)" "1"
expect_has "actual owner shown"        "${DRIFT_ACTUAL[0]}" "owner $ME"
reset_run; apply_files > /dev/null 2>&1
expect_has "chown called"              "$(cat "$CMDS")" "chown nobody $D/owned"

echo "== Problems =="
reset_run
load "files:
  - path: $D/does-not-exist
    mode: 644"
apply_files > "$TMP/out" 2>&1
expect_eq  "mode-only on missing file fails" "$COUNT_FAILED" "1"
reset_run; check_files
expect_eq  "missing file is drift"     "${DRIFT_ACTUAL[0]}" "file missing"

echo "== Dry run =="
reset_run
load "files:
  - path: $D/dry/run.txt
    content: hi
    mode: 600"
DRY_RUN=1; apply_files > "$TMP/out" 2>&1
expect_eq  "file not created"          "$([[ -e "$D/dry/run.txt" ]] && echo yes || echo no)" "no"
expect_has "plan shown"                "$(cat "$TMP/out")" "would be updated: created with content; mode 600"

echo "== state: absent =="
printf 'old\n' > "$D/old.conf"
reset_run
load "files:
  - path: $D/old.conf
    state: absent
  - path: $D/never.conf
    state: absent"
reset_run; check_files
expect_eq  "existing file is drift"    "${DRIFT_STATUS[0]}:${DRIFT_EXPECTED[0]}:${DRIFT_ACTUAL[0]}" "DRIFT:absent:present"
expect_eq  "missing file ok"           "${DRIFT_STATUS[1]}" "OK"
reset_run; apply_files > "$TMP/out" 2>&1
expect_eq  "file deleted"              "$([[ -e "$D/old.conf" ]] && echo yes || echo no)" "no"
expect_has "backup kept"               "$(cat "$BACKUP_DIR"/*old.conf.orig)" "old"
expect_has "deletion recorded for watch" "${CHANGED_PATHS[*]}" "$D/old.conf"
reset_run; mkdir -p "$D/adir"
load "files:
  - path: $D/adir
    state: absent"
apply_files > "$TMP/out" 2>&1
expect_eq  "directories are refused"   "$COUNT_FAILED" "1"

echo "== Content diff in the drift details =="
printf 'line one\nline TWO\nline three\n' > "$D/diffme"
reset_run
load "files:
  - path: $D/diffme
    content: \"line one\\nline two\\nline three\""
check_files
expect_has "diff removes wanted line"  "${DRIFT_DETAIL[0]}" "-line two"
expect_has "diff adds actual line"     "${DRIFT_DETAIL[0]}" "+line TWO"
expect_has "diff has labels"           "${DRIFT_DETAIL[0]}" "wanted (config)"

echo "== Changed paths are recorded =="
reset_run
load "files:
  - path: $D/watched.conf
    content: v1"
apply_files > /dev/null 2>&1
expect_eq  "changed file recorded"     "${CHANGED_PATHS[*]}" "$D/watched.conf"
reset_run; apply_files > /dev/null 2>&1
expect_eq  "unchanged file not recorded" "${#CHANGED_PATHS[@]}" "0"

finish
