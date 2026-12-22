#!/usr/bin/env bash
# lib/common.sh: helpers shared by every resource module.

DRY_RUN="${DRY_RUN:-0}"

# Where backup_file stores copies of files before they are changed.
BACKUP_DIR="${BACKUP_DIR:-/var/backups/confman}"

# Paths whose file changed during this run (services can 'watch' them).
CHANGED_PATHS=()

# Result counters for the apply summary.
COUNT_OK=0
COUNT_CHANGED=0
COUNT_FAILED=0

# run_cmd CMD ARGS...: run a command that changes the system.
# With --dry-run it only prints what it would run. Output from the command
# goes to the log file; on failure the output is also shown.
run_cmd() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_debug "dry run, skipped: $*"
        return 0
    fi
    log_debug "running: $*"
    local out rc=0
    out="$("$@" 2>&1)" || rc=$?
    if [[ -n "$out" ]]; then
        _log_to_file "CMD" "$out"
    fi
    if [[ "$rc" -ne 0 ]]; then
        log_error "command failed (exit $rc): $*"
        [[ -n "$out" ]] && printf '          %s\n' "$out" >&2
    fi
    return "$rc"
}

# would TEXT: "would TEXT" in a dry run, otherwise TEXT. For messages:
# log_changed "$(would "created") user alice"
would() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf 'would be %s' "$1"
    else
        printf '%s' "$1"
    fi
}

# result_ok / result_changed / result_failed MESSAGE: log and count one result.
result_ok()      { COUNT_OK=$((COUNT_OK + 1));           log_ok "$@"; }
result_changed() { COUNT_CHANGED=$((COUNT_CHANGED + 1)); log_changed "$@"; }
result_failed()  { COUNT_FAILED=$((COUNT_FAILED + 1));   log_error "$@"; }

# in_list ITEM LIST...: true if ITEM is one of LIST.
in_list() {
    local item="$1" x
    shift
    for x in "$@"; do
        [[ "$x" == "$item" ]] && return 0
    done
    return 1
}

# backup_name PATH: file name used for PATH's backups: /etc/motd -> etc_motd
backup_name() {
    local name="${1#/}"
    printf '%s' "${name//\//_}"
}

# backup_file PATH: copy PATH into $BACKUP_DIR before it is changed, e.g.
# /etc/motd -> $BACKUP_DIR/etc_motd.20261217-140200. Keeps mode and owner.
# The very first backup of a file is also kept as etc_motd.orig: the file
# as it was before confman ever touched it.
backup_file() {
    local path="$1" base copy
    [[ -f "$path" ]] || return 0
    mkdir -p "$BACKUP_DIR" || return 1
    base="$BACKUP_DIR/$(backup_name "$path")"
    copy="$base.$(date '+%Y%m%d-%H%M%S')"
    cp -p "$path" "$copy" || return 1
    if [[ ! -e "$base.orig" && ! -e "$base.created" ]]; then
        cp -p "$path" "$base.orig" || return 1
    fi
    echo "backup of $path saved to $copy"
}

# mark_created PATH: note that confman created PATH (it did not exist
# before), so an undo knows to delete it rather than restore it.
mark_created() {
    mkdir -p "$BACKUP_DIR" 2>/dev/null || return 0
    local base
    base="$BACKUP_DIR/$(backup_name "$1")"
    [[ -e "$base.orig" ]] || : > "$base.created"
}

# join_by SEPARATOR ITEMS...: print ITEMS joined by SEPARATOR.
join_by() {
    local sep="$1" out=""
    shift
    [[ $# -eq 0 ]] && return 0
    out="$1"
    shift
    local x
    for x in "$@"; do
        out+="$sep$x"
    done
    printf '%s' "$out"
}

# record_changed_path PATH: remember that PATH changed in this run.
record_changed_path() { CHANGED_PATHS+=("$1"); }

# path_changed PATH: true if PATH changed in this run.
path_changed() { in_list "$1" "${CHANGED_PATHS[@]}"; }

# syslog_msg PRIORITY MESSAGE: also send MESSAGE to the system log (journal
# or /var/log/syslog) with the tag 'confman', when 'logger' is available.
# View with: journalctl -t confman   or   grep confman /var/log/syslog
syslog_msg() {
    [[ "${CONFMAN_NO_SYSLOG:-0}" -eq 1 ]] && return 0
    command -v logger >/dev/null 2>&1 || return 0
    logger -t confman -p "user.$1" -- "$2" 2>/dev/null || true
}
