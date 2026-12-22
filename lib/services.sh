#!/usr/bin/env bash
# lib/services.sh: the 'services' section (systemd).
#
#   services:
#     - name: nginx                  (required) unit name; ".service" is added
#       running: yes                 (optional) yes = started, no = stopped
#       enabled: yes                 (optional) yes = starts at boot, no = not
#       watch: /etc/nginx/nginx.conf (optional) comma-separated files: if any
#                                    changed during this apply, restart
#
# Services are handled last, after packages are installed and config files
# are written. 'watch' is how a config-file change reaches the running
# program: confman restarts the service only when a watched file changed.
#
# Needs systemd. On systems without it (e.g. WSL without systemd enabled)
# every service is reported as failed, with a clear message.

SYSTEMD_RUN_DIR="${SYSTEMD_RUN_DIR:-/run/systemd/system}"

# ---- Desired state (filled by _svc_read_config) ----
S_NAME=""
S_UNIT=""
S_RUNNING=""     # yes, no or empty (do not care)
S_ENABLED=""     # yes, no or empty
S_WATCH=()

# ---- Current state (filled by _svc_read_state) ----
S_EXISTS=0
S_ACT_RUNNING=""
S_ACT_ENABLED=""

# systemd_available: true if systemd is managing this system.
systemd_available() {
    command -v systemctl >/dev/null 2>&1 && [[ -d "$SYSTEMD_RUN_DIR" ]]
}

_svc_read_config() {
    local i="$1" watch p
    S_NAME=$(cfg_get services "$i" name)
    S_UNIT="$S_NAME"
    [[ "$S_UNIT" == *.* ]] || S_UNIT="$S_UNIT.service"
    S_RUNNING=$(cfg_get services "$i" running)
    S_ENABLED=$(cfg_get services "$i" enabled)
    S_WATCH=()
    watch=$(cfg_get services "$i" watch)
    if [[ -n "$watch" ]]; then
        IFS=',' read -r -a S_WATCH <<< "$watch"
        for p in "${!S_WATCH[@]}"; do
            S_WATCH[p]=$(_trim "${S_WATCH[p]}")
        done
    fi
}

_svc_read_state() {
    S_EXISTS=0 S_ACT_RUNNING="" S_ACT_ENABLED=""
    systemctl cat "$S_UNIT" >/dev/null 2>&1 || return 0
    S_EXISTS=1
    if systemctl is-active --quiet "$S_UNIT" 2>/dev/null; then
        S_ACT_RUNNING=yes
    else
        S_ACT_RUNNING=no
    fi
    if [[ "$(systemctl is-enabled "$S_UNIT" 2>/dev/null)" == enabled ]]; then
        S_ACT_ENABLED=yes
    else
        S_ACT_ENABLED=no
    fi
}

# _svc_describe RUNNING ENABLED: e.g. "running, enabled".
_svc_describe() {
    local parts=()
    [[ -n "$S_RUNNING" ]] && parts+=("$([[ "$1" == yes ]] && echo running || echo stopped)")
    [[ -n "$S_ENABLED" ]] && parts+=("$([[ "$2" == yes ]] && echo enabled || echo disabled)")
    join_by ", " "${parts[@]}"
}

# _svc_watched_change: print the first watched path that changed in this run.
_svc_watched_change() {
    local p
    for p in "${S_WATCH[@]}"; do
        if path_changed "$p"; then
            printf '%s' "$p"
            return 0
        fi
    done
    return 1
}

# --------------------------------------------------------------------------
# ensure_service INDEX: make services[INDEX] match the config.
# --------------------------------------------------------------------------
ensure_service() {
    _svc_read_config "$1"
    local unit="$S_UNIT" changes=() failed=0 changed_file=""

    if ! systemd_available; then
        result_failed "service $S_NAME: systemd is not running on this system"
        return 0
    fi
    _svc_read_state
    if [[ "$S_EXISTS" -eq 0 ]]; then
        result_failed "service $S_NAME: unit $unit not found (is its package installed?)"
        return 0
    fi

    # Boot setting first, then the running state.
    if [[ -n "$S_ENABLED" && "$S_ENABLED" != "$S_ACT_ENABLED" ]]; then
        local verb=enable
        [[ "$S_ENABLED" == no ]] && verb=disable
        if run_cmd systemctl "$verb" "$unit"; then changes+=("${verb}d"); else failed=1; fi
    fi

    if [[ -n "$S_RUNNING" && "$S_RUNNING" != "$S_ACT_RUNNING" ]]; then
        local verb=start
        [[ "$S_RUNNING" == no ]] && verb=stop
        if run_cmd systemctl "$verb" "$unit"; then
            [[ "$verb" == start ]] && changes+=("started") || changes+=("stopped")
        else
            failed=1
        fi
    elif [[ "$S_ACT_RUNNING" == yes && "$S_RUNNING" != no ]] && changed_file=$(_svc_watched_change); then
        # Already running and a watched file changed: reload the new config.
        if run_cmd systemctl restart "$unit"; then
            changes+=("restarted because $changed_file changed")
        else
            failed=1
        fi
    fi

    local summary
    summary=$(join_by "; " "${changes[@]}")
    if [[ "$failed" -eq 1 ]]; then
        result_failed "service $S_NAME not fully updated${summary:+ (done: $summary)}; see: systemctl status $unit"
    elif [[ ${#changes[@]} -eq 0 ]]; then
        result_ok "service $S_NAME is already $(_svc_describe "$S_ACT_RUNNING" "$S_ACT_ENABLED")"
    else
        result_changed "service $S_NAME $(would "updated"): $summary"
    fi
}

# --------------------------------------------------------------------------
# check_service INDEX: record whether services[INDEX] has drifted.
# --------------------------------------------------------------------------
check_service() {
    _svc_read_config "$1"
    local wanted
    wanted=$(_svc_describe "$S_RUNNING" "$S_ENABLED")

    if ! systemd_available; then
        drift_found "service:$S_NAME" "$wanted" "cannot check: systemd not running"
        return 0
    fi
    _svc_read_state
    if [[ "$S_EXISTS" -eq 0 ]]; then
        drift_found "service:$S_NAME" "$wanted" "unit not found"
        return 0
    fi

    local actual
    actual=$(_svc_describe "$S_ACT_RUNNING" "$S_ACT_ENABLED")
    if [[ ( -z "$S_RUNNING" || "$S_RUNNING" == "$S_ACT_RUNNING" ) &&
          ( -z "$S_ENABLED" || "$S_ENABLED" == "$S_ACT_ENABLED" ) ]]; then
        drift_ok "service:$S_NAME" "$wanted" "$actual"
    else
        drift_found "service:$S_NAME" "$wanted" "$actual"
    fi
}

apply_services() {
    local i n
    n=$(cfg_count services)
    [[ "$n" -eq 0 ]] && return 0
    log_section "Services ($n)"
    for ((i = 0; i < n; i++)); do
        ensure_service "$i"
    done
}

check_services() {
    local i n
    n=$(cfg_count services)
    for ((i = 0; i < n; i++)); do
        check_service "$i"
    done
}
