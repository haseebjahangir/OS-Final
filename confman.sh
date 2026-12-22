#!/usr/bin/env bash
# confman.sh: a shell-based configuration management tool.
#
# Reads a YAML-like config file describing the desired state of the system
# (users, packages, environment variables, files, services), applies it,
# and reports configuration drift.
#
# Usage: see `./confman.sh --help`.

set -euo pipefail

readonly CONFMAN_VERSION="2.0.0"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly LIB_DIR="$SCRIPT_DIR/lib"
readonly LOG_DIR="$SCRIPT_DIR/logs"

# Where 'schedule' writes its cron jobs (overridable for tests).
CRON_DIR="${CRON_DIR:-/etc/cron.d}"

# ---- Exit codes (also listed in usage) ----
readonly EXIT_OK=0          # success / no drift
readonly EXIT_DRIFT=1       # check found drift
readonly EXIT_CONFIG=2      # bad arguments or bad config file
readonly EXIT_NOT_ROOT=3    # apply/check/schedule need root
readonly EXIT_FAILED=4      # apply: some changes failed, or already running

# Sections in the order they are applied: packages before files, because
# config files often belong to a package; services last, so they start
# with their packages installed and their config files in place.
readonly APPLY_ORDER=(users packages env files services)
readonly REPORT_FORMATS=(text json html)

# ---- Options (set by parse_args) ----
COMMAND=""
CONFIG_FILE=""
DRY_RUN=0
VERBOSE=0
QUIET=0
ONLY_SECTIONS=()
SAVE_REPORT=1
REPORT_FORMAT=text
REPORT_OUTPUT=""        # file path, "-" for stdout, empty = logs/drift_<time>.<ext>
EVERY_MINUTES=30        # schedule: how often
SCHEDULE_FIX=0          # schedule: run apply (self-healing) instead of check

# shellcheck source=lib/logger.sh
source "$LIB_DIR/logger.sh"
# shellcheck source=lib/parser.sh
source "$LIB_DIR/parser.sh"
# shellcheck source=lib/common.sh
source "$LIB_DIR/common.sh"
# shellcheck source=lib/drift.sh
source "$LIB_DIR/drift.sh"
# shellcheck source=lib/users.sh
source "$LIB_DIR/users.sh"
# shellcheck source=lib/packages.sh
source "$LIB_DIR/packages.sh"
# shellcheck source=lib/env.sh
source "$LIB_DIR/env.sh"
# shellcheck source=lib/files.sh
source "$LIB_DIR/files.sh"
# shellcheck source=lib/services.sh
source "$LIB_DIR/services.sh"

# --------------------------------------------------------------------------
# usage: print help text.
# --------------------------------------------------------------------------
usage() {
    cat <<EOF
confman $CONFMAN_VERSION: shell-based configuration management tool

Usage:
  ./confman.sh <command> [config-file] [options]

Commands:
  apply       Make the system match the config file
  check       Report configuration drift; changes nothing
  validate    Check the config file only (syntax and values)
  schedule    Run 'check' (or 'apply' with --fix) automatically with cron
  unschedule  Remove the cron job for a config (or all, with no config)
  help        Show this help

Options:
  -n, --dry-run         With apply: show what would change, change nothing
                        (does not need root)
  -o, --only SECTIONS   Only handle these sections, comma-separated:
                        ${APPLY_ORDER[*]}
  -f, --format FORMAT   With check: format of the saved report:
                        text (default), json or html
      --output FILE     With check: save the report to FILE instead of
                        logs/drift_<time>.<ext>; '-' prints only the report
      --no-report       With check: do not save a report file
  -q, --quiet           Only print warnings, errors and a short summary
      --every MINUTES   With schedule: how often (default 30; under 60, or
                        whole hours such as 120)
      --fix             With schedule: run apply instead of check, so drift
                        is repaired automatically
  -v, --verbose         Show debug output
  -h, --help            Show this help
  -V, --version         Show the version

Exit codes:
  $EXIT_OK  success / no drift
  $EXIT_DRIFT  drift found (check)
  $EXIT_CONFIG  bad arguments or config file
  $EXIT_NOT_ROOT  must be run as root (apply, check, schedule; not apply --dry-run)
  $EXIT_FAILED  some changes failed, or another apply is running (apply)

Files:
  logs/confman.log           log of every run
  logs/drift_<time>.*        saved drift reports
  logs/cron.log              output of scheduled runs
  /var/backups/confman/      copies of files taken before they are changed
  $CRON_DIR/confman-*      cron jobs made by 'schedule'

Examples:
  ./confman.sh validate configs/config.yaml
  ./confman.sh apply configs/config.yaml --dry-run
  sudo ./confman.sh apply configs/config.yaml
  sudo ./confman.sh check configs/config.yaml --format html
  sudo ./confman.sh check configs/config.yaml --format json --output - | jq .summary
  sudo ./confman.sh schedule configs/config.yaml --every 15
EOF
}

# --------------------------------------------------------------------------
# parse_args "$@": fill COMMAND, CONFIG_FILE and the option flags.
# Options may appear anywhere on the command line.
# --------------------------------------------------------------------------
parse_args() {
    local positional=() s

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)    usage; exit "$EXIT_OK" ;;
            -V|--version) echo "confman $CONFMAN_VERSION"; exit "$EXIT_OK" ;;
            -n|--dry-run) DRY_RUN=1 ;;
            -v|--verbose) VERBOSE=1 ;;
            -q|--quiet)   QUIET=1 ;;
            --no-report)  SAVE_REPORT=0 ;;
            --fix)        SCHEDULE_FIX=1 ;;
            -o|--only|-f|--format|--output|--every)
                [[ $# -ge 2 ]] || die "$EXIT_CONFIG" "$1 needs a value (see --help)"
                _set_option "$1" "$2"
                shift
                ;;
            --only=*|--format=*|--output=*|--every=*)
                _set_option "${1%%=*}" "${1#*=}" ;;
            --)           shift; positional+=("$@"); break ;;
            -*)           die "$EXIT_CONFIG" "Unknown option: $1 (see --help)" ;;
            *)            positional+=("$1") ;;
        esac
        shift
    done

    for s in "${ONLY_SECTIONS[@]}"; do
        in_list "$s" "${APPLY_ORDER[@]}" \
            || die "$EXIT_CONFIG" "Unknown section in --only: '$s' (choose from: ${APPLY_ORDER[*]})"
    done
    in_list "$REPORT_FORMAT" "${REPORT_FORMATS[@]}" \
        || die "$EXIT_CONFIG" "Unknown report format '$REPORT_FORMAT' (choose from: ${REPORT_FORMATS[*]})"
    if [[ ! "$EVERY_MINUTES" =~ ^[0-9]+$ || "$EVERY_MINUTES" -lt 1 || "$EVERY_MINUTES" -gt 1440 ]]; then
        die "$EXIT_CONFIG" "--every needs a number of minutes from 1 to 1440, got '$EVERY_MINUTES'"
    fi

    if [[ ${#positional[@]} -eq 0 ]]; then
        usage >&2
        exit "$EXIT_CONFIG"
    fi

    COMMAND="${positional[0]}"
    CONFIG_FILE="${positional[1]:-}"

    if [[ ${#positional[@]} -gt 2 ]]; then
        die "$EXIT_CONFIG" "Too many arguments: ${positional[*]:2}"
    fi

    # Printing only the report: nothing else may go to stdout.
    [[ "$REPORT_OUTPUT" == "-" ]] && QUIET=1
    return 0
}

# _set_option NAME VALUE: store an option that takes a value.
_set_option() {
    case "$1" in
        -o|--only)   IFS=',' read -r -a ONLY_SECTIONS <<< "$2" ;;
        -f|--format) REPORT_FORMAT="$2" ;;
        --output)    REPORT_OUTPUT="$2" ;;
        --every)     EVERY_MINUTES="$2" ;;
    esac
}

# --------------------------------------------------------------------------
# Helpers shared by the commands.
# --------------------------------------------------------------------------

# require_root: stop unless running as root (apply/check touch system files).
require_root() {
    if [[ "$(id -u)" -ne 0 ]]; then
        die "$EXIT_NOT_ROOT" "'$COMMAND' must be run as root. Try: sudo $0 $COMMAND $CONFIG_FILE"
    fi
}

# require_config: stop unless a readable config file was given.
require_config() {
    if [[ -z "$CONFIG_FILE" ]]; then
        die "$EXIT_CONFIG" "'$COMMAND' needs a config file. Example: $0 $COMMAND configs/config.yaml"
    fi
    if [[ ! -f "$CONFIG_FILE" ]]; then
        die "$EXIT_CONFIG" "Config file not found: $CONFIG_FILE"
    fi
    if [[ ! -r "$CONFIG_FILE" ]]; then
        die "$EXIT_CONFIG" "Config file is not readable: $CONFIG_FILE"
    fi
}

# section_selected SECTION: true unless --only was given without SECTION.
section_selected() {
    [[ ${#ONLY_SECTIONS[@]} -eq 0 ]] || in_list "$1" "${ONLY_SECTIONS[@]}"
}

# acquire_lock: allow only one 'apply' at a time. Uses flock on a lock file;
# the lock is released automatically when the script exits.
acquire_lock() {
    command -v flock >/dev/null 2>&1 || return 0
    local lock_file=/run/lock/confman.lock
    [[ -d /run/lock ]] || lock_file=/tmp/confman.lock
    exec 9> "$lock_file" || die "$EXIT_FAILED" "Cannot open lock file $lock_file"
    flock -n 9 || die "$EXIT_FAILED" "Another confman apply is already running (lock: $lock_file)"
    log_debug "lock acquired: $lock_file"
}

# abs_path FILE: FILE as an absolute path (the file must exist).
abs_path() {
    printf '%s/%s' "$(cd "$(dirname "$1")" && pwd)" "$(basename "$1")"
}

# cron_file_for CONFIG: /etc/cron.d/confman-<config name>. cron ignores
# files with dots in their names, so only letters, digits, - and _ are kept.
cron_file_for() {
    local name
    name=$(basename "$1")
    name="${name%.*}"
    name="${name//[^A-Za-z0-9_-]/_}"
    printf '%s/confman-%s' "$CRON_DIR" "$name"
}

# on_exit: runs when the script ends, for any reason.
on_exit() {
    local rc=$?
    _log_to_file "INFO" "===== confman finished, exit code $rc, ${SECONDS}s ====="
}

# on_interrupt: Ctrl+C or kill.
on_interrupt() {
    echo >&2
    log_error "Interrupted. Changes made so far are kept; run apply again to finish."
    exit 130
}

# --------------------------------------------------------------------------
# Commands
# --------------------------------------------------------------------------

cmd_validate() {
    require_config
    log_section "Validate: $CONFIG_FILE"
    load_config "$CONFIG_FILE"          # exits with code 2 if invalid
    log_ok "Config is valid: $(cfg_summary)."
    if [[ "$VERBOSE" -eq 1 ]]; then
        cfg_dump
    fi
}

cmd_apply() {
    local section summary
    require_config
    load_config "$CONFIG_FILE"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        require_root
        acquire_lock
    fi

    log_section "Apply: $CONFIG_FILE"
    [[ "$DRY_RUN" -eq 1 ]] && log_info "Dry run: nothing will be changed."
    [[ ${#ONLY_SECTIONS[@]} -gt 0 ]] && log_info "Only these sections: ${ONLY_SECTIONS[*]}"

    for section in "${APPLY_ORDER[@]}"; do
        section_selected "$section" || continue
        case "$section" in
            users)    apply_users ;;
            packages) apply_packages ;;
            env)      apply_env ;;
            files)    apply_files ;;
            services) apply_services ;;
        esac
    done

    summary="$COUNT_OK already correct, $COUNT_CHANGED $(would "changed"), $COUNT_FAILED failed"
    log_section "Summary"
    log_info "$summary (${SECONDS}s)"
    if [[ "$QUIET" -eq 1 && $((COUNT_CHANGED + COUNT_FAILED)) -gt 0 ]]; then
        printf 'confman apply %s: %s\n' "$CONFIG_FILE" "$summary"
    fi

    if [[ "$DRY_RUN" -eq 0 ]]; then
        if [[ "$COUNT_FAILED" -gt 0 ]]; then
            syslog_msg err "apply $CONFIG_FILE: $summary"
        elif [[ "$COUNT_CHANGED" -gt 0 ]]; then
            syslog_msg notice "apply $CONFIG_FILE: $summary"
        fi
    fi

    if [[ "$COUNT_FAILED" -gt 0 ]]; then
        log_warn "Some changes failed; see the messages above and $LOG_FILE"
        exit "$EXIT_FAILED"
    fi
    if [[ "$DRY_RUN" -eq 1 && "$COUNT_CHANGED" -gt 0 ]]; then
        log_info "Run without --dry-run (as root) to make these changes."
    fi
}

cmd_check() {
    local section report="" drifted
    require_config
    load_config "$CONFIG_FILE"
    require_root
    log_section "Drift check: $CONFIG_FILE"

    for section in "${APPLY_ORDER[@]}"; do
        section_selected "$section" || continue
        case "$section" in
            users)    check_users ;;
            packages) check_packages ;;
            env)      check_envs ;;
            files)    check_files ;;
            services) check_services ;;
        esac
    done

    drifted=$(drift_count)
    if [[ "$REPORT_OUTPUT" == "-" ]]; then
        # Only the report, on stdout, e.g. for: | jq
        case "$REPORT_FORMAT" in
            json) _drift_render_json ;;
            html) _drift_render_html ;;
            *)    _drift_render_text 0 ;;
        esac
    else
        if [[ -n "$REPORT_OUTPUT" ]]; then
            report="$REPORT_OUTPUT"
        elif [[ "$SAVE_REPORT" -eq 1 ]]; then
            local ext=txt
            [[ "$REPORT_FORMAT" == text ]] || ext="$REPORT_FORMAT"
            report="$LOG_DIR/drift_$(date '+%Y%m%d-%H%M%S').$ext"
        fi
        drift_report "$report" "$REPORT_FORMAT"
    fi

    if [[ "$drifted" -gt 0 ]]; then
        syslog_msg warning "check $CONFIG_FILE: $drifted of ${#DRIFT_RESOURCE[@]} resources drifted"
        exit "$EXIT_DRIFT"
    fi
    syslog_msg info "check $CONFIG_FILE: no drift (${#DRIFT_RESOURCE[@]} resources)"
}

cmd_schedule() {
    local cfg cron_file when action
    require_config
    load_config "$CONFIG_FILE"
    require_root

    cfg=$(abs_path "$CONFIG_FILE")
    cron_file=$(cron_file_for "$cfg")
    action=check
    [[ "$SCHEDULE_FIX" -eq 1 ]] && action=apply

    # Turn minutes into a cron time.
    if [[ "$EVERY_MINUTES" -lt 60 ]]; then
        when="*/$EVERY_MINUTES * * * *"
    elif (( EVERY_MINUTES % 60 == 0 )); then
        local hours=$((EVERY_MINUTES / 60))
        if [[ "$hours" -ge 24 ]]; then when="0 0 * * *"; else when="0 */$hours * * *"; fi
    else
        die "$EXIT_CONFIG" "--every must be under 60 minutes or whole hours (60, 120, ...), got $EVERY_MINUTES"
    fi

    local line
    line=$(printf '%s root bash %q %s %q --quiet >> %q 2>&1' \
        "$when" "$SCRIPT_DIR/confman.sh" "$action" "$cfg" "$LOG_DIR/cron.log")

    mkdir -p "$CRON_DIR"
    {
        echo "# Made by confman on $(date '+%Y-%m-%d %H:%M'). Remove with:"
        echo "#   sudo $SCRIPT_DIR/confman.sh unschedule $cfg"
        echo "SHELL=/bin/bash"
        echo "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        echo "$line"
    } > "$cron_file"
    chmod 644 "$cron_file"

    log_section "Schedule"
    log_changed "cron job written to $cron_file"
    log_info "runs: confman $action $cfg, every $EVERY_MINUTES minute(s)"
    log_info "output goes to $LOG_DIR/cron.log; results also go to the system log (journalctl -t confman)"
    if [[ "$SCHEDULE_FIX" -eq 1 ]]; then
        log_warn "--fix: drift will be repaired automatically, without asking"
    fi
    if command -v pgrep >/dev/null 2>&1 && ! pgrep -x cron >/dev/null 2>&1 && ! pgrep -x crond >/dev/null 2>&1; then
        log_warn "cron does not seem to be running. Start it with: sudo service cron start"
    fi
}

cmd_unschedule() {
    require_root
    local files=() f
    if [[ -n "$CONFIG_FILE" ]]; then
        files=("$(cron_file_for "$CONFIG_FILE")")
    else
        for f in "$CRON_DIR"/confman-*; do
            [[ -e "$f" ]] && files+=("$f")
        done
    fi

    log_section "Unschedule"
    local removed=0
    for f in "${files[@]}"; do
        if [[ -e "$f" ]]; then
            rm -f "$f"
            log_changed "removed $f"
            removed=$((removed + 1))
        fi
    done
    [[ "$removed" -eq 0 ]] && log_ok "no confman cron jobs to remove"
    return 0
}

# --------------------------------------------------------------------------
# main: parse arguments and dispatch to the command.
# --------------------------------------------------------------------------
main() {
    trap on_exit EXIT
    trap on_interrupt INT TERM

    parse_args "$@"

    init_log "$LOG_DIR/confman.log" "$*"
    log_debug "command=$COMMAND config=$CONFIG_FILE dry_run=$DRY_RUN verbose=$VERBOSE quiet=$QUIET only=${ONLY_SECTIONS[*]:-all} format=$REPORT_FORMAT"

    case "$COMMAND" in
        apply)      cmd_apply ;;
        check)      cmd_check ;;
        validate)   cmd_validate ;;
        schedule)   cmd_schedule ;;
        unschedule) cmd_unschedule ;;
        help)       usage ;;
        *)          die "$EXIT_CONFIG" "Unknown command: $COMMAND (see --help)" ;;
    esac
}

main "$@"
