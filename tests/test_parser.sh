#!/usr/bin/env bash
# tests/test_parser.sh: automated tests for lib/parser.sh.
# Runs without root. Usage: bash tests/test_parser.sh

set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$TEST_DIR")"
EXIT_CONFIG=2
NO_COLOR=1
source "$ROOT_DIR/lib/logger.sh"
source "$ROOT_DIR/lib/parser.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        %s\n' "$1" "$2"; }

# parse_text TEXT: write TEXT to a file, then parse and validate it.
parse_text() {
    printf '%s\n' "$1" > "$TMP/c.yaml"
    parse_config "$TMP/c.yaml" || true
    validate_config || true
}

# expect_valid NAME TEXT
expect_valid() {
    parse_text "$2"
    if [[ ${#CFG_ERRORS[@]} -eq 0 ]]; then
        pass "$1"
    else
        fail "$1" "unexpected errors: ${CFG_ERRORS[*]}"
    fi
}

# expect_error NAME TEXT EXPECTED_SUBSTRING
expect_error() {
    parse_text "$2"
    local all="${CFG_ERRORS[*]:-}"
    if [[ "$all" == *"$3"* ]]; then
        pass "$1"
    else
        fail "$1" "expected an error containing '$3', got: ${all:-<none>}"
    fi
}

# expect_eq NAME ACTUAL EXPECTED
expect_eq() {
    if [[ "$2" == "$3" ]]; then
        pass "$1"
    else
        fail "$1" "expected '$3', got '$2'"
    fi
}

echo "== Parsing values =="
parse_text 'users:
  - name: alice      # a comment
    shell: "/bin/bash"
    groups: '"'"'sudo,docker'"'"'
files:
  - path: /etc/motd
    content: "Hello: world # not a comment"'
expect_eq "unquoted value, comment stripped" "$(cfg_get users 0 name)" "alice"
expect_eq "double-quoted value"              "$(cfg_get users 0 shell)" "/bin/bash"
expect_eq "single-quoted value"              "$(cfg_get users 0 groups)" "sudo,docker"
expect_eq "colon and # kept inside quotes"   "$(cfg_get files 0 content)" "Hello: world # not a comment"
expect_eq "item count"                       "$(cfg_count users)" "1"
expect_eq "missing section counts 0"         "$(cfg_count packages)" "0"
expect_eq "missing field gives default"      "$(cfg_get users 0 home /home/alice)" "/home/alice"
expect_eq "line number recorded"             "${CFG_LINE[users.0.shell]}" "3"

printf 'users:\r\n  - name: carol\r\n' > "$TMP/crlf.yaml"
parse_config "$TMP/crlf.yaml" || true
expect_eq "Windows line endings tolerated" "$(cfg_get users 0 name)" "carol"

echo "== Valid configs =="
expect_valid "sample config.yaml" "$(cat "$ROOT_DIR/configs/config.yaml")"
expect_valid "empty file" ""
expect_valid "comments only" "# nothing here"
expect_valid "empty section" "users:"
expect_valid "env with empty value" 'env:
  - key: EMPTY
    value: ""'

echo "== Syntax errors =="
expect_error "tab indentation"       $'users:\n\t- name: a'                  "tab character"
expect_error "unknown section"       $'firewall:\n  - name: x'               "unknown section 'firewall'"
expect_error "duplicate section"     $'users:\nusers:'                        "appears twice"
expect_error "top-level key: value"  'name: alice'                            "expected a section header"
expect_error "line before section"   '  - name: alice'                        "before any section"
expect_error "bad indentation"       $'users:\n  - name: a\n      shell: /bin/sh' "bad indentation"
expect_error "field without item"    $'users:\n    name: a'                   "outside a list item"
expect_error "item without key"      $'packages:\n  - curl'                   "must look like '- key: value'"
expect_error "unknown field"         $'packages:\n  - name: a\n    version: 1' "unknown field 'version'"
expect_error "field given twice"     $'packages:\n  - name: a\n    name: b'   "given twice"
expect_error "unterminated quote"    $'files:\n  - path: /x\n    content: "hi' "unterminated double quote"
expect_error "error has line number" $'users:\n  - name: a\n      shell: /bin/sh' "line 3:"

echo "== Validation errors =="
expect_error "missing identifying field" $'users:\n  - shell: /bin/sh'               "has no 'name'"
expect_error "bad user name"             $'users:\n  - name: Alice'                  "invalid user name"
expect_error "relative shell"            $'users:\n  - name: a\n    shell: bash'     "absolute path"
expect_error "bad groups list"           $'users:\n  - name: a\n    groups: a, b'    "comma-separated"
expect_error "duplicate user"            $'users:\n  - name: a\n  - name: a'         "duplicate users entry 'a'"
expect_error "bad env name"              $'env:\n  - key: 1X\n    value: y'          "invalid variable name"
expect_error "env without value"         $'env:\n  - key: X'                         "has no 'value'"
expect_error "bad package name"          $'packages:\n  - name: "bad name"'          "invalid package name"
expect_error "relative file path"        $'files:\n  - path: etc/x\n    mode: 644'   "must be absolute"
expect_error "content and line together" $'files:\n  - path: /x\n    content: a\n    line: b' "both 'content' and 'line'"
expect_error "file sets nothing"         $'files:\n  - path: /x'                     "sets nothing"
expect_error "bad mode"                  $'files:\n  - path: /x\n    mode: 999'      "must be octal"
expect_error "bad owner"                 $'files:\n  - path: /x\n    owner: "a b"'   "owner for '/x'"

echo "== state: absent =="
expect_valid "absent items need only a name" 'users:
  - name: olduser
    state: absent
env:
  - key: OLD_VAR
    state: absent
packages:
  - name: telnet
    state: absent
files:
  - path: /etc/old.conf
    state: absent'
expect_eq    "cfg_state default is present" "$(cfg_state users 0)" "absent"
expect_valid "state: present is allowed" $'packages:\n  - name: curl\n    state: present'
expect_error "bad state value"          $'packages:\n  - name: curl\n    state: gone'         "must be 'present' or 'absent'"
expect_error "absent with other fields" $'users:\n  - name: a\n    shell: /bin/sh\n    state: absent' "cannot also set: shell"
expect_error "absent env with value"    $'env:\n  - key: A\n    value: 1\n    state: absent' "cannot also set: value"
expect_error "absent still checks name" $'users:\n  - name: Bad\n    state: absent'      "invalid user name"

echo "== services =="
expect_valid "valid service" 'services:
  - name: nginx
    running: yes
    enabled: no
    watch: /etc/nginx/nginx.conf, /etc/nginx/conf.d/x.conf'
expect_error "running must be yes/no"   $'services:\n  - name: x\n    running: maybe'   "must be yes or no"
expect_error "service sets nothing"     $'services:\n  - name: x\n    watch: /etc/x'    "sets nothing"
expect_error "watch must be absolute"   $'services:\n  - name: x\n    running: yes\n    watch: etc/x' "absolute paths"
expect_error "bad service name"         $'services:\n  - name: "a b"\n    running: yes' "invalid service name"
expect_error "services has no state"    $'services:\n  - name: x\n    state: absent'    "unknown field 'state'"

echo "== broken.yaml =="
parse_text "$(cat "$ROOT_DIR/configs/broken.yaml")"
if [[ ${#CFG_ERRORS[@]} -ge 12 ]]; then
    pass "broken.yaml reports all 12 planted mistakes (${#CFG_ERRORS[@]} errors)"
else
    fail "broken.yaml reports all 12 planted mistakes" "only ${#CFG_ERRORS[@]}: ${CFG_ERRORS[*]}"
fi

echo
echo "Passed: $PASS  Failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
