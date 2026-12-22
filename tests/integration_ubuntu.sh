#!/usr/bin/env bash
# tests/integration_ubuntu.sh: end-to-end test on a REAL Ubuntu/Debian system.
#
# It runs confman.sh for real with configs/test_integration.yaml: creates
# test users (cmtest_ann, cmtest_ben), a group (cmtest_grp), installs the
# small package 'sl', sets CONFMAN_TEST_* in /etc/environment and writes
# files under /tmp/confman-it. Then it breaks things, checks that drift is
# reported, fixes it, tries the report formats, 'state: absent', scheduling
# and (where systemd runs) services, and finally removes everything it created.
#
# Needs root and an internet connection (for apt).
# Usage: sudo bash tests/integration_ubuntu.sh

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFMAN="$ROOT_DIR/confman.sh"
CFG="$ROOT_DIR/configs/test_integration.yaml"
export NO_COLOR=1

PASS=0
FAIL=0
OUT=""
RC=0
SL_WAS_INSTALLED=0

pass() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n        %s\n' "$1" "$2"; }
expect_eq()  { if [[ "$2" == "$3" ]];   then pass "$1"; else fail "$1" "expected '$3', got '$2'"; fi; }
expect_has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "expected to contain '$3'"; fi; }

# cm ARGS...: run confman, keep its output in OUT and exit code in RC.
cm() {
    OUT=$(bash "$CONFMAN" "$@" 2>&1)
    RC=$?
}

cleanup() {
    echo
    echo "== Cleaning up =="
    userdel -r cmtest_ann >/dev/null 2>&1
    userdel -r cmtest_ben >/dev/null 2>&1
    groupdel cmtest_grp   >/dev/null 2>&1
    sed -i '/^CONFMAN_TEST_/d' /etc/environment
    rm -rf /home/cmtest_ann /home/cmtest_ben     # in case userdel ran without -r
    rm -rf /tmp/confman-it /tmp/confman-it-cron /tmp/confman-it-remove.yaml /var/backups/confman/tmp_confman-it_*
    if [[ "$SL_WAS_INSTALLED" -eq 0 ]] && dpkg-query -W -f='${Status}' sl 2>/dev/null | grep -q "ok installed"; then
        DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq sl >/dev/null 2>&1
    fi
    echo "  test users, group, env lines, files and package removed"
}

# ---------------------------------------------------------------- checks ----
if [[ "$(id -u)" -ne 0 ]]; then
    echo "Run as root: sudo bash tests/integration_ubuntu.sh"
    exit 3
fi
if ! command -v apt-get >/dev/null 2>&1; then
    echo "This test needs an apt-based system (Ubuntu or Debian)."
    exit 1
fi
dpkg-query -W -f='${Status}' sl 2>/dev/null | grep -q "ok installed" && SL_WAS_INSTALLED=1
cleanup >/dev/null 2>&1          # start from a clean state
trap cleanup EXIT

echo "== 1. validate =="
cm validate "$CFG"
expect_eq "validate exits 0" "$RC" "0"

echo "== 2. apply --dry-run changes nothing =="
cm apply "$CFG" --dry-run
expect_eq  "dry run exits 0"           "$RC" "0"
expect_has "dry run lists changes"     "$OUT" "would be created"
expect_eq  "user not created"          "$(id -u cmtest_ann >/dev/null 2>&1 && echo yes || echo no)" "no"
expect_eq  "file not created"          "$([[ -e /tmp/confman-it/motd ]] && echo yes || echo no)" "no"

echo "== 3. apply =="
cm apply "$CFG"
expect_eq  "apply exits 0"             "$RC" "0"
expect_eq  "user created, bash"        "$(getent passwd cmtest_ann | cut -d: -f7)" "/bin/bash"
expect_eq  "second user, sh"           "$(getent passwd cmtest_ben | cut -d: -f7)" "/bin/sh"
expect_has "user in group"             "$(id -nG cmtest_ann)" "cmtest_grp"
expect_eq  "home created"              "$([[ -d /home/cmtest_ann ]] && echo yes || echo no)" "yes"
expect_eq  "package installed"         "$(dpkg-query -W -f='${Status}' sl 2>/dev/null)" "install ok installed"
expect_has "env A set"                 "$(cat /etc/environment)" 'CONFMAN_TEST_A="hello"'
expect_has "env B set"                 "$(cat /etc/environment)" 'CONFMAN_TEST_B="two words"'
expect_eq  "file content"              "$(cat /tmp/confman-it/motd)" $'Integration test\nmanaged by confman'
expect_eq  "file mode 600"             "$(stat -c %a /tmp/confman-it/motd)" "600"
expect_eq  "line file owner"           "$(stat -c %U:%G /tmp/confman-it/app.conf)" "root:cmtest_grp"
expect_eq  "line file mode 640"        "$(stat -c %a /tmp/confman-it/app.conf)" "640"

echo "== 4. apply again is idempotent =="
cm apply "$CFG"
expect_eq  "exits 0"                   "$RC" "0"
expect_has "nothing changed"           "$OUT" "7 already correct, 0 changed, 0 failed"

echo "== 5. check: no drift =="
cm check "$CFG" --no-report
expect_eq  "check exits 0"             "$RC" "0"
expect_has "all compliant"             "$OUT" "7 checked, 7 compliant, 0 drifted"

echo "== 6. break things by hand =="
usermod -s /bin/sh cmtest_ann
sed -i 's/^CONFMAN_TEST_A=.*/CONFMAN_TEST_A="changed"/' /etc/environment
echo "hacked" > /tmp/confman-it/motd
sed -i '/max_connections/d' /tmp/confman-it/app.conf
DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq sl >/dev/null 2>&1
echo "  changed a shell, an env value, a file, removed a line and a package"

echo "== 7. check: drift found =="
cm check "$CFG"
expect_eq  "check exits 1"             "$RC" "1"
expect_has "5 drifted"                 "$OUT" "7 checked, 2 compliant, 5 drifted"
expect_has "user drift shown"          "$OUT" "user:cmtest_ann"
expect_has "env drift shown"           "$OUT" 'actual:   "changed"'
expect_has "package drift shown"       "$OUT" "package:sl"
expect_has "report saved"              "$OUT" "Report saved to"

echo "== 8. apply fixes the drift =="
cm apply "$CFG"
expect_eq  "apply exits 0"             "$RC" "0"
expect_has "5 changed"                 "$OUT" "2 already correct, 5 changed, 0 failed"
expect_has "backup made"               "$(ls /var/backups/confman/)" "tmp_confman-it_motd"
cm check "$CFG" --no-report
expect_eq  "check exits 0 again"       "$RC" "0"

echo "== 9. options and errors =="
cm check "$CFG" --only users --no-report
expect_has "--only users checks 2"     "$OUT" "2 checked"
cm validate "$ROOT_DIR/configs/broken.yaml"
expect_eq  "broken config exits 2"     "$RC" "2"
cm frobnicate "$CFG"
expect_eq  "unknown command exits 2"   "$RC" "2"

echo "== 10. report formats =="
cm check "$CFG" --format json --output -
expect_eq  "json exit 0"               "$RC" "0"
if command -v python3 >/dev/null 2>&1; then
    expect_eq "json is valid" "$(printf '%s' "$OUT" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["summary"]["checked"])')" "7"
fi
cm check "$CFG" --format html --output /tmp/confman-it/report.html
expect_has "html report"               "$(cat /tmp/confman-it/report.html)" "<!DOCTYPE html>"
echo "changed by hand" > /tmp/confman-it/motd
cm check "$CFG" --no-report
expect_has "content diff shown"        "$OUT" "| +changed by hand"
cm apply "$CFG" --quiet
expect_eq  "quiet apply one line"      "$OUT" "confman apply $CFG: 6 already correct, 1 changed, 0 failed"

echo "== 11. state: absent =="
cat > /tmp/confman-it-remove.yaml <<'EOF2'
users:
  - name: cmtest_ben
    state: absent
packages:
  - name: sl
    state: absent
env:
  - key: CONFMAN_TEST_B
    state: absent
files:
  - path: /tmp/confman-it/app.conf
    state: absent
EOF2
cm check /tmp/confman-it-remove.yaml --no-report
expect_has "4 to remove"               "$OUT" "4 checked, 0 compliant, 4 drifted"
cm apply /tmp/confman-it-remove.yaml
expect_eq  "removal exits 0"           "$RC" "0"
expect_eq  "user removed"              "$(id -u cmtest_ben >/dev/null 2>&1 && echo yes || echo no)" "no"
expect_eq  "package removed"           "$(dpkg-query -W -f='${Status}' sl 2>/dev/null | grep -c 'ok installed')" "0"
expect_eq  "env removed"               "$(grep -c '^CONFMAN_TEST_B=' /etc/environment)" "0"
expect_eq  "file removed"              "$([[ -e /tmp/confman-it/app.conf ]] && echo yes || echo no)" "no"
expect_eq  "other env kept"            "$(grep -c '^CONFMAN_TEST_A=' /etc/environment)" "1"
cm apply /tmp/confman-it-remove.yaml
expect_has "second removal: nothing"   "$OUT" "4 already correct, 0 changed"

echo "== 12. schedule =="
export CRON_DIR=/tmp/confman-it-cron
cm schedule "$CFG" --every 10
expect_has "cron line"                 "$(cat /tmp/confman-it-cron/confman-test_integration)" "*/10 * * * * root bash"
cm unschedule "$CFG"
expect_eq  "cron job removed"          "$([[ -e /tmp/confman-it-cron/confman-test_integration ]] && echo yes || echo no)" "no"
unset CRON_DIR

echo "== 13. services (only where systemd runs) =="
if [[ -d /run/systemd/system ]] && systemctl is-active --quiet cron 2>/dev/null; then
    printf 'services:\n  - name: cron\n    running: yes\n' > /tmp/confman-it/svc.yaml
    cm apply /tmp/confman-it/svc.yaml
    expect_has "running service left alone" "$OUT" "service cron is already running"
    cm check /tmp/confman-it/svc.yaml --no-report
    expect_eq  "service check exits 0"    "$RC" "0"
else
    echo "  SKIP  systemd or the cron service is not running here"
fi

echo
echo "Passed: $PASS  Failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
