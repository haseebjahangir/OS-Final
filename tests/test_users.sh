#!/usr/bin/env bash
# tests/test_users.sh: tests for lib/users.sh.
#
# The real system commands (getent, id, useradd, usermod, groupadd) are
# replaced by shell functions that work on fake passwd/group files in a temp
# folder. So these tests need no root and change nothing on the machine.
# Usage: bash tests/test_users.sh

set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$TEST_DIR")"
EXIT_CONFIG=2
NO_COLOR=1
source "$ROOT_DIR/lib/logger.sh"
source "$ROOT_DIR/lib/parser.sh"
source "$ROOT_DIR/lib/common.sh"
source "$ROOT_DIR/lib/drift.sh"
source "$ROOT_DIR/lib/users.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
FAIL_CMD=""          # name of a mocked command that should fail

pass() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        %s\n' "$1" "$2"; }
expect_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "expected '$3', got '$2'"; fi; }
expect_has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "expected to contain '$3', got '$2'"; fi; }

# ---------------------------------------------------------------- mocks ----
_record() { echo "$*" >> "$TMP/cmds"; }

getent() {
    local file="$TMP/$1"
    grep -m1 "^$2:" "$file" 2>/dev/null || return 2
}

id() {
    # Only 'id -nG NAME' is used: primary group, then groups listing NAME.
    local name="$2"
    awk -F: -v u="$name" '
        $1 == u { primary = $1 }
        { n = split($4, m, ","); for (i = 1; i <= n; i++) if (m[i] == u) extra = extra " " $1 }
        END { print primary extra }' "$TMP/group"
}

groupadd() {
    _record groupadd "$@"
    [[ "$FAIL_CMD" == groupadd ]] && return 1
    echo "$1:x:2000:" >> "$TMP/group"
}

_add_member() {   # _add_member GROUP USER
    awk -F: -v OFS=: -v g="$1" -v u="$2" \
        '$1 == g { $4 = ($4 == "" ? u : $4 "," u) } { print }' "$TMP/group" > "$TMP/g.new"
    mv "$TMP/g.new" "$TMP/group"
}

useradd() {
    _record useradd "$@"
    [[ "$FAIL_CMD" == useradd ]] && return 1
    local shell=/bin/sh home="" groups="" name
    while [[ $# -gt 1 ]]; do
        case "$1" in
            -m) ;;
            -s) shell="$2"; shift ;;
            -d) home="$2"; shift ;;
            -G) groups="$2"; shift ;;
        esac
        shift
    done
    name="$1"
    echo "$name:x:1001:1001::${home:-/home/$name}:$shell" >> "$TMP/passwd"
    echo "$name:x:1001:" >> "$TMP/group"
    local g
    IFS=',' read -r -a gs <<< "$groups"
    for g in "${gs[@]}"; do _add_member "$g" "$name"; done
}

usermod() {
    _record usermod "$@"
    [[ "$FAIL_CMD" == usermod ]] && return 1
    local name="${!#}" g
    case "$1" in
        -s) _set_passwd_field "$name" 7 "$2" ;;
        -d) _set_passwd_field "$name" 6 "$2" ;;
        -aG) IFS=',' read -r -a gs <<< "$2"
             for g in "${gs[@]}"; do _add_member "$g" "$name"; done ;;
    esac
}

_set_passwd_field() {   # _set_passwd_field USER FIELD VALUE
    awk -F: -v OFS=: -v u="$1" -v f="$2" -v v="$3" \
        '$1 == u { $f = v } { print }' "$TMP/passwd" > "$TMP/p.new"
    mv "$TMP/p.new" "$TMP/passwd"
}

# ---------------------------------------------------------------- helpers ----

# reset_system: empty fake system with root and a 'sudo' group.
reset_system() {
    echo "root:x:0:0:root:/root:/bin/bash" > "$TMP/passwd"
    printf 'root:x:0:\nsudo:x:27:\n' > "$TMP/group"
    : > "$TMP/cmds"
}

# reset_run: clear counters and drift records between runs.
reset_run() {
    COUNT_OK=0 COUNT_CHANGED=0 COUNT_FAILED=0
    DRIFT_RESOURCE=() DRIFT_EXPECTED=() DRIFT_ACTUAL=() DRIFT_STATUS=() DRIFT_DETAIL=()
    DRY_RUN=0 FAIL_CMD=""
    : > "$TMP/cmds"
}

load() {   # load CONFIG_TEXT
    printf '%s\n' "$1" > "$TMP/c.yaml"
    parse_config "$TMP/c.yaml" && validate_config || { echo "bad test config: ${CFG_ERRORS[*]}"; exit 1; }
}

user_field() { getent passwd "$1" | cut -d: -f"$2"; }   # user_field USER FIELD
cmd_count() { grep -c . "$TMP/cmds"; }

CONFIG='users:
  - name: alice
    shell: /bin/bash
    groups: sudo
  - name: bob
    shell: /bin/sh'

# ------------------------------------------------------------------ tests ----
echo "== Fresh apply =="
reset_system; reset_run; load "$CONFIG"
apply_users > "$TMP/out" 2>&1
expect_eq  "2 users changed"            "$COUNT_CHANGED" "2"
expect_eq  "no failures"                "$COUNT_FAILED" "0"
expect_eq  "alice created with bash"    "$(user_field alice 7)" "/bin/bash"
expect_eq  "bob created with sh"        "$(user_field bob 7)" "/bin/sh"
expect_has "alice added to sudo"        "$(id -nG alice)" "sudo"
expect_has "useradd got -m -s -G"       "$(cat "$TMP/cmds")" "useradd -m -s /bin/bash -G sudo alice"
expect_has "output says created"        "$(cat "$TMP/out")" "[CHANGED] user alice created"

echo "== Second apply is idempotent =="
reset_run
apply_users > "$TMP/out" 2>&1
expect_eq "2 users already correct" "$COUNT_OK" "2"
expect_eq "nothing changed"         "$COUNT_CHANGED" "0"
expect_eq "no commands run"         "$(cmd_count)" "0"

echo "== Check with no drift =="
reset_run
check_users
expect_eq "2 resources checked" "${#DRIFT_RESOURCE[@]}" "2"
expect_eq "0 drifted"           "$(drift_count)" "0"

echo "== Drift detected =="
_set_passwd_field alice 7 /bin/sh                       # change shell by hand
sed -i 's/^sudo:x:27:alice$/sudo:x:27:/' "$TMP/group"   # remove from sudo
reset_run
check_users
expect_eq  "1 drifted"                     "$(drift_count)" "1"
expect_eq  "drifted resource is alice"     "${DRIFT_RESOURCE[0]}/${DRIFT_STATUS[0]}" "user:alice/DRIFT"
expect_has "actual shows wrong shell"      "${DRIFT_ACTUAL[0]}" "shell /bin/sh"
expect_has "actual shows missing group"    "${DRIFT_ACTUAL[0]}" "not in groups sudo"
expect_has "expected shows wanted shell"   "${DRIFT_EXPECTED[0]}" "shell /bin/bash"
expect_eq  "bob not drifted"               "${DRIFT_STATUS[1]}" "OK"
expect_eq  "check runs no commands"        "$(cmd_count)" "0"

echo "== Apply fixes the drift =="
reset_run
apply_users > "$TMP/out" 2>&1
expect_eq  "1 changed, 1 ok"         "$COUNT_CHANGED/$COUNT_OK" "1/1"
expect_has "shell change reported"   "$(cat "$TMP/out")" "shell /bin/sh -> /bin/bash"
expect_has "group change reported"   "$(cat "$TMP/out")" "added to groups sudo"
expect_eq  "shell fixed"             "$(user_field alice 7)" "/bin/bash"
reset_run; check_users
expect_eq  "no drift after fix"      "$(drift_count)" "0"

echo "== Dry run changes nothing =="
reset_system; reset_run; load "$CONFIG"
DRY_RUN=1
apply_users > "$TMP/out" 2>&1
expect_eq  "reports 2 would change"  "$COUNT_CHANGED" "2"
expect_has "message says would be"   "$(cat "$TMP/out")" "user alice would be created"
expect_eq  "no commands run"         "$(cmd_count)" "0"
expect_eq  "alice not created"       "$(user_field alice 1)" ""

echo "== Missing group is created =="
reset_system; reset_run
load 'users:
  - name: carol
    groups: devs,sudo'
apply_users > "$TMP/out" 2>&1
expect_has "groupadd devs run"       "$(cat "$TMP/cmds")" "groupadd devs"
expect_has "carol in devs"           "$(id -nG carol)" "devs"
expect_has "carol in sudo"           "$(id -nG carol)" "sudo"

echo "== Home directory change =="
reset_system; reset_run
load $'users:\n  - name: dave'
apply_users > /dev/null 2>&1
load $'users:\n  - name: dave\n    home: /srv/dave'
reset_run
apply_users > "$TMP/out" 2>&1
expect_has "usermod -d -m run"       "$(cat "$TMP/cmds")" "usermod -d /srv/dave -m dave"
expect_eq  "home updated"            "$(user_field dave 6)" "/srv/dave"

echo "== Failures =="
reset_system; reset_run
load $'users:\n  - name: erin\n    shell: /bin/no-such-shell'
apply_users > "$TMP/out" 2>&1
expect_eq  "missing shell fails"     "$COUNT_FAILED" "1"
expect_has "reason given"            "$(cat "$TMP/out")" "is not installed"
expect_eq  "useradd not run"         "$(cmd_count)" "0"

reset_system; reset_run; load "$CONFIG"
FAIL_CMD=useradd
apply_users > "$TMP/out" 2>&1
expect_eq  "useradd failure counted" "$COUNT_FAILED" "2"
expect_has "failure reported"        "$(cat "$TMP/out")" "could not be created"

reset_run; load "$CONFIG"
FAIL_CMD=""; apply_users > /dev/null 2>&1               # create users
_set_passwd_field bob 7 /bin/bash
reset_run; FAIL_CMD=usermod
apply_users > "$TMP/out" 2>&1
expect_eq  "usermod failure counted" "$COUNT_FAILED" "1"
expect_has "partial update reported" "$(cat "$TMP/out")" "user bob only partly updated"

echo "== state: absent =="
reset_system; reset_run; load "$CONFIG"
apply_users > /dev/null 2>&1                                # create alice and bob
load $'users:\n  - name: alice\n    state: absent\n  - name: ghost\n    state: absent'
userdel() { _record userdel "$@"; sed -i "/^$1:/d" "$TMP/passwd"; }
reset_run; check_users
expect_eq  "existing user is drift"    "${DRIFT_STATUS[0]}:${DRIFT_ACTUAL[0]}" "DRIFT:present"
expect_eq  "missing user is ok"        "${DRIFT_STATUS[1]}" "OK"
reset_run; apply_users > "$TMP/out" 2>&1
expect_has "userdel run"               "$(cat "$TMP/cmds")" "userdel alice"
expect_has "home kept message"         "$(cat "$TMP/out")" "home folder /home/alice kept"
expect_has "ghost already absent"      "$(cat "$TMP/out")" "user ghost is already absent"
expect_eq  "alice gone"                "$(user_field alice 1)" ""
reset_run; apply_users > /dev/null 2>&1
expect_eq  "second run: nothing to do" "$COUNT_OK/$COUNT_CHANGED" "2/0"

echo "== Removal safety =="
reset_system; reset_run
echo "daemon:x:1:1::/usr/sbin:/usr/sbin/nologin" >> "$TMP/passwd"
load $'users:\n  - name: root\n    state: absent\n  - name: daemon\n    state: absent'
apply_users > "$TMP/out" 2>&1
expect_eq  "root and system user kept" "$COUNT_FAILED" "2"
expect_has "root reason"               "$(cat "$TMP/out")" "it is root"
expect_has "system account reason"     "$(cat "$TMP/out")" "system account (UID 1)"
expect_eq  "no userdel"                "$(grep -c userdel "$TMP/cmds")" "0"
reset_system; reset_run; load "$CONFIG"; apply_users > /dev/null 2>&1
SUDO_USER=bob; load $'users:\n  - name: bob\n    state: absent'
reset_run; apply_users > "$TMP/out" 2>&1; unset SUDO_USER
expect_has "sudo user kept"            "$(cat "$TMP/out")" "the user running confman"

echo
echo "Passed: $PASS  Failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
