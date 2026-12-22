#!/usr/bin/env bash
# tests/test_packages.sh: tests for lib/packages.sh. apt-get and dpkg-query
# are replaced by shell functions using a fake list of installed packages,
# so nothing is really installed. Usage: bash tests/test_packages.sh

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
source "$ROOT_DIR/lib/packages.sh"

INSTALLED="$TMP/installed"
CMDS="$TMP/cmds"
FAIL_INSTALL=""

# ---- mocks ----
dpkg-query() {
    local name="${!#}"
    grep -qx "$name" "$INSTALLED" && printf 'install ok installed'
    return 0
}
apt-get() {
    echo "apt-get $*" >> "$CMDS"
    if [[ "$1" == install ]]; then
        local name="${!#}"
        [[ "$name" == "$FAIL_INSTALL" ]] && return 100
        echo "$name" >> "$INSTALLED"
    fi
    return 0
}

reset_pkgs() {
    printf 'curl\n' > "$INSTALLED"
    : > "$CMDS"
    reset_run
    PKG_MANAGER="" APT_UPDATED=0 FAIL_INSTALL=""
}

CONFIG='packages:
  - name: curl
  - name: tree
  - name: htop'

echo "== Detection =="
reset_pkgs; detect_pkg_manager
expect_eq "apt detected" "$PKG_MANAGER" "apt"

echo "== Install missing packages =="
reset_pkgs; load "$CONFIG"
apply_packages > "$TMP/out" 2>&1
expect_eq  "curl ok, 2 installed"      "$COUNT_OK/$COUNT_CHANGED" "1/2"
expect_eq  "apt-get update ran once"   "$(grep -c 'apt-get update' "$CMDS")" "1"
expect_has "tree installed"            "$(cat "$CMDS")" "apt-get install -y -qq tree"
expect_has "htop installed"            "$(cat "$CMDS")" "apt-get install -y -qq htop"
expect_not "curl not reinstalled"      "$(cat "$CMDS")" "install -y -qq curl"
expect_eq  "noninteractive set"        "${DEBIAN_FRONTEND:-}" "noninteractive"

echo "== Idempotent =="
: > "$CMDS"; reset_run; APT_UPDATED=0
apply_packages > /dev/null 2>&1
expect_eq "3 already installed"        "$COUNT_OK" "3"
expect_eq "no apt-get at all"          "$(grep -c . "$CMDS")" "0"

echo "== Check =="
reset_run; check_packages
expect_eq "no drift"                   "$(drift_count)" "0"
sed -i '/^tree$/d' "$INSTALLED"
reset_run; check_packages
expect_eq "1 drift after removal"      "$(drift_count)" "1"
expect_eq "drift is tree"              "${DRIFT_RESOURCE[1]}:${DRIFT_ACTUAL[1]}" "package:tree:not installed"

echo "== Install failure =="
reset_pkgs; load "$CONFIG"; FAIL_INSTALL=htop
apply_packages > "$TMP/out" 2>&1
expect_eq  "1 failed"                  "$COUNT_FAILED" "1"
expect_has "failure explained"         "$(cat "$TMP/out")" "package htop could not be installed"

echo "== Dry run =="
reset_pkgs; load "$CONFIG"; DRY_RUN=1
apply_packages > "$TMP/out" 2>&1
expect_eq  "nothing run"               "$(grep -c . "$CMDS")" "0"
expect_has "says would be installed"   "$(cat "$TMP/out")" "package tree would be installed"

echo "== No package manager =="
reset_pkgs; load "$CONFIG"; PKG_MANAGER=none
apply_packages > "$TMP/out" 2>&1
expect_eq  "all 3 fail"                "$COUNT_FAILED" "3"
reset_run; PKG_MANAGER=none; check_packages
expect_eq  "check reports 3 drift"     "$(drift_count)" "3"

echo "== state: absent =="
reset_pkgs; printf 'curl\ntelnet\n' > "$INSTALLED"
apt-get() {
    echo "apt-get $*" >> "$CMDS"
    [[ "$1" == remove ]] && sed -i "/^${!#}$/d" "$INSTALLED"
    return 0
}
load $'packages:\n  - name: telnet\n    state: absent\n  - name: ftp\n    state: absent'
reset_run; check_packages
expect_eq  "installed is drift"        "${DRIFT_STATUS[0]}:${DRIFT_ACTUAL[0]}" "DRIFT:installed"
expect_eq  "not installed is ok"       "${DRIFT_STATUS[1]}" "OK"
reset_run; apply_packages > "$TMP/out" 2>&1
expect_has "apt-get remove run"        "$(cat "$CMDS")" "apt-get remove -y -qq telnet"
expect_has "removal reported"          "$(cat "$TMP/out")" "package telnet removed"
expect_has "ftp already absent"        "$(cat "$TMP/out")" "package ftp is already absent"
expect_not "no apt-get update for removals" "$(cat "$CMDS")" "update"

finish
