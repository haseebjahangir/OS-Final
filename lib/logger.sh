#!/usr/bin/env bash
# lib/logger.sh: output and logging helpers for confman.
#
# Every message goes to the terminal (coloured when it is a terminal) and,
# without colour codes, to the log file in $LOG_FILE.

# ---- Colours (only when stdout is a terminal and NO_COLOR is not set) ----
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_RESET=$'\e[0m'
    C_RED=$'\e[31m'
    C_GREEN=$'\e[32m'
    C_YELLOW=$'\e[33m'
    C_BLUE=$'\e[34m'
    C_CYAN=$'\e[36m'
    C_BOLD=$'\e[1m'
else
    C_RESET='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_CYAN='' C_BOLD=''
fi

# Set by confman.sh; defaults keep the logger usable on its own.
LOG_FILE="${LOG_FILE:-/dev/null}"
VERBOSE="${VERBOSE:-0}"
QUIET="${QUIET:-0}"     # 1 = only warnings and errors go to the terminal (all still logged)

# init_log FILE: start a new log section in FILE (creating its folder).
init_log() {
    LOG_FILE="$1"
    shift
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    if ! { : >> "$LOG_FILE"; } 2>/dev/null; then
        LOG_FILE=/dev/null          # cannot write the log: carry on without it
    fi
    _log_to_file "INFO" "===== confman started: $* ====="
}

# _log_to_file LEVEL MESSAGE: append one timestamped, colour-free line.
_log_to_file() {
    printf '%s [%-7s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" >> "$LOG_FILE" 2>/dev/null || true
}

# _log LEVEL COLOUR TAG MESSAGE...: print to the terminal and the log file.
_log() {
    local level="$1" colour="$2" tag="$3"
    shift 3
    local msg="$*"
    if [[ "$QUIET" -eq 0 || "$level" == WARN || "$level" == ERROR ]]; then
        printf '%s%s%s %s\n' "$colour" "$tag" "$C_RESET" "$msg"
    fi
    _log_to_file "$level" "$msg"
}

log_info()    { _log "INFO"    "$C_BLUE"   "[INFO]   " "$@"; }
log_ok()      { _log "OK"      "$C_GREEN"  "[OK]     " "$@"; }
log_changed() { _log "CHANGED" "$C_CYAN"   "[CHANGED]" "$@"; }
log_warn()    { _log "WARN"    "$C_YELLOW" "[WARN]   " "$@" >&2; }
log_error()   { _log "ERROR"   "$C_RED"    "[ERROR]  " "$@" >&2; }

# log_debug: only shown with --verbose, but always written to the log file.
log_debug() {
    if [[ "$VERBOSE" -eq 1 ]]; then
        _log "DEBUG" "" "[DEBUG]  " "$@"
    else
        _log_to_file "DEBUG" "$*"
    fi
}

# log_section TITLE: a bold heading between groups of output.
log_section() {
    [[ "$QUIET" -eq 1 ]] || printf '\n%s== %s ==%s\n' "$C_BOLD" "$*" "$C_RESET"
    _log_to_file "INFO" "== $* =="
}

# die CODE MESSAGE...: log an error and exit with CODE.
die() {
    local code="$1"
    shift
    log_error "$@"
    exit "$code"
}
