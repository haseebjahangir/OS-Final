#!/usr/bin/env bash
# tests/test_services.sh: tests for lib/services.sh. systemctl is replaced by
# a function that keeps fake unit states in files, so no real service is
# touched. Usage: bash tests/test_services.sh

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
source "$ROOT_DIR/lib/services.sh"

SYSTEMD_RUN_DIR="$TMP/systemd"      # pretend systemd is running
mkdir -p "$SYSTEMD_RUN_DIR"
UNITS="$TMP/units"                   # lines: unit active(yes/no) enabled(yes/no)
CMDS="$TMP/cmds"
FAIL_VERB=""

# ---- mock ----
_unit_field() { awk -v u="$1" -v f="$2" '$1 == u { print $f }' "$UNITS"; }
_set_unit()   { awk -v u="$1" -v f="$2" -v v="$3" '$1 == u { $f = v } { print }' "$UNITS" > "$UNITS.new" && mv "$UNITS.new" "$UNITS"; }
systemctl() {
    local verb="$1" unit="${!#}"
    case "$verb" in
        cat)        grep -q "^$unit " "$UNITS" ;;
        is-active)  [[ "$(_unit_field "$unit" 2)" == yes ]] ;;
        is-enabled) [[ "$(_unit_field "$unit" 3)" == yes ]] && echo enabled || echo disabled ;;
        *)
            echo "systemctl $*" >> "$CMDS"
            [[ "$verb" == "$FAIL_VERB" ]] && return 1
            case "$verb" in
                start)   _set_unit "$unit" 2 yes ;;
                stop)    _set_unit "$unit" 2 no ;;
                restart) _set_unit "$unit" 2 yes ;;
                enable)  _set_unit "$unit" 3 yes ;;
                disable) _set_unit "$unit" 3 no ;;
            esac
            ;;
    esac
}

reset_units() {
    printf 'nginx.service no no\ncron.service yes yes\n' > "$UNITS"
    : > "$CMDS"
    reset_run
    FAIL_VERB=""
}

CONFIG='services:
  - name: nginx
    running: yes
    enabled: yes
    watch: /etc/nginx/conf.d/site.conf
  - name: cron
    running: yes'

echo "== Start and enable =="
reset_units; load "$CONFIG"
apply_services > "$TMP/out" 2>&1
expect_eq  "1 changed, 1 ok"           "$COUNT_CHANGED/$COUNT_OK" "1/1"
expect_has "enabled"                   "$(cat "$CMDS")" "systemctl enable nginx.service"
expect_has "started"                   "$(cat "$CMDS")" "systemctl start nginx.service"
expect_has "reported"                  "$(cat "$TMP/out")" "service nginx updated: enabled; started"
expect_has "cron already ok"           "$(cat "$TMP/out")" "service cron is already running"

echo "== Idempotent and check =="
: > "$CMDS"; reset_run; apply_services > /dev/null 2>&1
expect_eq  "nothing to do"             "$COUNT_OK/$(grep -c . "$CMDS")" "2/0"
reset_run; check_services
expect_eq  "no drift"                  "$(drift_count)" "0"

echo "== Drift: stopped and disabled by hand =="
_set_unit nginx.service 2 no; _set_unit nginx.service 3 no
reset_run; check_services
expect_eq  "nginx drifted"             "${DRIFT_STATUS[0]}" "DRIFT"
expect_eq  "expected text"             "${DRIFT_EXPECTED[0]}" "running, enabled"
expect_eq  "actual text"               "${DRIFT_ACTUAL[0]}" "stopped, disabled"

echo "== watch: restart when a watched file changed =="
reset_units; _set_unit nginx.service 2 yes; _set_unit nginx.service 3 yes; load "$CONFIG"
record_changed_path /etc/nginx/conf.d/site.conf
apply_services > "$TMP/out" 2>&1
expect_has "restarted"                 "$(cat "$CMDS")" "systemctl restart nginx.service"
expect_has "reason given"              "$(cat "$TMP/out")" "restarted because /etc/nginx/conf.d/site.conf changed"
: > "$CMDS"; reset_run; apply_services > /dev/null 2>&1
expect_eq  "no restart without change" "$(grep -c restart "$CMDS")" "0"

echo "== watch: a service that is being started is not also restarted =="
reset_units; load "$CONFIG"
record_changed_path /etc/nginx/conf.d/site.conf
apply_services > /dev/null 2>&1
expect_eq  "start only"                "$(grep -c restart "$CMDS")/$(grep -c 'start nginx' "$CMDS")" "0/1"

echo "== Stop and disable =="
reset_units
load $'services:\n  - name: cron\n    running: no\n    enabled: no'
apply_services > /dev/null 2>&1
expect_has "stopped"                   "$(cat "$CMDS")" "systemctl stop cron.service"
expect_has "disabled"                  "$(cat "$CMDS")" "systemctl disable cron.service"

echo "== Problems =="
reset_units
load $'services:\n  - name: nosuch\n    running: yes'
apply_services > "$TMP/out" 2>&1
expect_has "unknown unit fails"        "$(cat "$TMP/out")" "unit nosuch.service not found"
reset_run; check_services
expect_eq  "unknown unit is drift"     "${DRIFT_ACTUAL[0]}" "unit not found"

reset_units; load "$CONFIG"; FAIL_VERB=start
apply_services > "$TMP/out" 2>&1
expect_eq  "start failure counted"     "$COUNT_FAILED" "1"
expect_has "status hint"               "$(cat "$TMP/out")" "systemctl status nginx.service"

reset_units; load "$CONFIG"; SYSTEMD_RUN_DIR="$TMP/no-systemd"
apply_services > "$TMP/out" 2>&1
expect_eq  "no systemd: both fail"     "$COUNT_FAILED" "2"
expect_has "explained"                 "$(cat "$TMP/out")" "systemd is not running"
reset_run; check_services
expect_eq  "no systemd: check drift"   "${DRIFT_ACTUAL[0]}" "cannot check: systemd not running"
SYSTEMD_RUN_DIR="$TMP/systemd"

echo "== Dry run =="
reset_units; load "$CONFIG"; DRY_RUN=1
apply_services > "$TMP/out" 2>&1
expect_eq  "nothing run"               "$(grep -c . "$CMDS")" "0"
expect_has "would be"                  "$(cat "$TMP/out")" "service nginx would be updated"

finish
