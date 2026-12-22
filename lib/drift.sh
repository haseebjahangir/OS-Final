#!/usr/bin/env bash
# lib/drift.sh: collects drift results from the check_* functions and
# prints the drift report.
#
# Each check_* function calls drift_ok or drift_found once per resource.
# drift_report then prints a table, the full details of every drifted
# resource (with a line-by-line diff for changed file content) and a
# summary, and can save the report as text, JSON or HTML.

DRIFT_RESOURCE=()   # e.g. "user:alice"
DRIFT_EXPECTED=()   # what the config wants
DRIFT_ACTUAL=()     # what the system has
DRIFT_STATUS=()     # OK or DRIFT
DRIFT_DETAIL=()     # extra text, e.g. a diff (may be empty)

# Columns longer than this are shortened in the table (details show all).
DRIFT_COL_MAX=38

# drift_ok RESOURCE EXPECTED [ACTUAL]: the resource matches the config.
drift_ok() {
    DRIFT_RESOURCE+=("$1")
    DRIFT_EXPECTED+=("$2")
    DRIFT_ACTUAL+=("${3:-$2}")
    DRIFT_STATUS+=("OK")
    DRIFT_DETAIL+=("")
    log_debug "no drift: $1"
}

# drift_found RESOURCE EXPECTED ACTUAL [DETAIL]: the resource differs.
drift_found() {
    DRIFT_RESOURCE+=("$1")
    DRIFT_EXPECTED+=("$2")
    DRIFT_ACTUAL+=("$3")
    DRIFT_STATUS+=("DRIFT")
    DRIFT_DETAIL+=("${4:-}")
    log_debug "drift: $1 expected [$2] actual [$3]"
}

# drift_count: number of drifted resources.
drift_count() {
    local s n=0
    for s in "${DRIFT_STATUS[@]}"; do
        [[ "$s" == "DRIFT" ]] && n=$((n + 1))
    done
    printf '%s' "$n"
}

# _shorten TEXT MAX: TEXT cut to MAX characters, ending in "..." if cut.
_shorten() {
    local text="$1" max="$2"
    if [[ ${#text} -le $max ]]; then
        printf '%s' "$text"
    else
        printf '%s...' "${text:0:$((max - 3))}"
    fi
}

_report_host() { hostname 2>/dev/null || echo unknown; }

# --------------------------------------------------------------------------
# Text format
# --------------------------------------------------------------------------

# _drift_render_text USE_COLOUR: the full text report (colour 1 = terminal).
_drift_render_text() {
    local colour="$1" i n=${#DRIFT_RESOURCE[@]} drifted
    local w_res=8 w_exp=8 w_act=6 len
    local c_ok="" c_drift="" c_bold="" c_reset=""
    if [[ "$colour" -eq 1 ]]; then
        c_ok="$C_GREEN" c_drift="$C_RED" c_bold="$C_BOLD" c_reset="$C_RESET"
    fi
    drifted=$(drift_count)

    # Column widths from the data, capped at DRIFT_COL_MAX.
    for ((i = 0; i < n; i++)); do
        len=${#DRIFT_RESOURCE[i]}; ((len > w_res)) && w_res=$len
        len=${#DRIFT_EXPECTED[i]}; ((len > w_exp)) && w_exp=$len
        len=${#DRIFT_ACTUAL[i]};   ((len > w_act)) && w_act=$len
    done
    ((w_res > DRIFT_COL_MAX)) && w_res=$DRIFT_COL_MAX
    ((w_exp > DRIFT_COL_MAX)) && w_exp=$DRIFT_COL_MAX
    ((w_act > DRIFT_COL_MAX)) && w_act=$DRIFT_COL_MAX
    local rule
    rule=$(printf '%*s' "$((w_res + w_exp + w_act + 6 + 6))" '' | tr ' ' '-')

    printf '%s=== Configuration Drift Report: %s ===%s\n' "$c_bold" "$(date '+%Y-%m-%d %H:%M')" "$c_reset"
    printf 'Config: %s    Host: %s\n\n' "${CONFIG_FILE:-?}" "$(_report_host)"
    printf '%s%-*s  %-*s  %-*s  %s%s\n' "$c_bold" "$w_res" "RESOURCE" "$w_exp" "EXPECTED" "$w_act" "ACTUAL" "STATUS" "$c_reset"
    printf '%s\n' "$rule"
    for ((i = 0; i < n; i++)); do
        local status_c="$c_ok"
        [[ "${DRIFT_STATUS[i]}" == "DRIFT" ]] && status_c="$c_drift"
        printf '%-*s  %-*s  %-*s  %s%s%s\n' \
            "$w_res" "$(_shorten "${DRIFT_RESOURCE[i]}" "$w_res")" \
            "$w_exp" "$(_shorten "${DRIFT_EXPECTED[i]}" "$w_exp")" \
            "$w_act" "$(_shorten "${DRIFT_ACTUAL[i]}" "$w_act")" \
            "$status_c" "${DRIFT_STATUS[i]}" "$c_reset"
    done
    printf '%s\n' "$rule"
    printf 'Total: %d checked, %d compliant, %s%d drifted%s\n' \
        "$n" "$((n - drifted))" "$([[ "$drifted" -gt 0 ]] && printf '%s' "$c_drift")" "$drifted" "$c_reset"

    if [[ "$drifted" -gt 0 ]]; then
        printf '\n%sDrift details:%s\n' "$c_bold" "$c_reset"
        for ((i = 0; i < n; i++)); do
            [[ "${DRIFT_STATUS[i]}" == "DRIFT" ]] || continue
            printf '  %s%s%s\n' "$c_drift" "${DRIFT_RESOURCE[i]}" "$c_reset"
            printf '      expected: %s\n' "${DRIFT_EXPECTED[i]}"
            printf '      actual:   %s\n' "${DRIFT_ACTUAL[i]}"
            if [[ -n "${DRIFT_DETAIL[i]}" ]]; then
                printf '%s\n' "${DRIFT_DETAIL[i]}" | sed 's/^/        | /'
            fi
        done
        printf '\nRun "sudo ./confman.sh apply %s" to fix the drift.\n' "${CONFIG_FILE:-<config>}"
    else
        printf '\n%sThe system matches the configuration.%s\n' "$c_ok" "$c_reset"
    fi
}

# _drift_render_short: one summary line plus one line per drifted resource
# (used with --quiet, e.g. from cron).
_drift_render_short() {
    local i n=${#DRIFT_RESOURCE[@]} drifted
    drifted=$(drift_count)
    printf 'confman check %s: %d checked, %d drifted\n' "${CONFIG_FILE:-?}" "$n" "$drifted"
    for ((i = 0; i < n; i++)); do
        [[ "${DRIFT_STATUS[i]}" == "DRIFT" ]] || continue
        printf '  DRIFT %s: expected %s; actual %s\n' "${DRIFT_RESOURCE[i]}" "${DRIFT_EXPECTED[i]}" "${DRIFT_ACTUAL[i]}"
    done
}

# --------------------------------------------------------------------------
# JSON format
# --------------------------------------------------------------------------

# json_escape TEXT: TEXT as a JSON string, with the quotes.
json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '"%s"' "$s"
}

_drift_render_json() {
    local i n=${#DRIFT_RESOURCE[@]} drifted sep=""
    drifted=$(drift_count)
    printf '{\n'
    printf '  "tool": "confman",\n'
    printf '  "generated": %s,\n' "$(json_escape "$(date '+%Y-%m-%dT%H:%M:%S%z')")"
    printf '  "host": %s,\n' "$(json_escape "$(_report_host)")"
    printf '  "config": %s,\n' "$(json_escape "${CONFIG_FILE:-}")"
    printf '  "summary": { "checked": %d, "compliant": %d, "drifted": %d },\n' "$n" "$((n - drifted))" "$drifted"
    printf '  "resources": ['
    for ((i = 0; i < n; i++)); do
        printf '%s\n    {"resource": %s, "status": %s, "expected": %s, "actual": %s, "detail": %s}' \
            "$sep" \
            "$(json_escape "${DRIFT_RESOURCE[i]}")" "$(json_escape "${DRIFT_STATUS[i]}")" \
            "$(json_escape "${DRIFT_EXPECTED[i]}")" "$(json_escape "${DRIFT_ACTUAL[i]}")" \
            "$(json_escape "${DRIFT_DETAIL[i]}")"
        sep=","
    done
    [[ "$n" -gt 0 ]] && printf '\n  '
    printf ']\n}\n'
}

# --------------------------------------------------------------------------
# HTML format: one self-contained page, no external files.
# --------------------------------------------------------------------------

# html_escape TEXT
# (sed, not ${var//x/y}: in Bash 5.2 an '&' in that replacement means
# "the matched text", which would break the escaping.)
html_escape() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'
}

_drift_render_html() {
    local i n=${#DRIFT_RESOURCE[@]} drifted verdict cls
    drifted=$(drift_count)
    if [[ "$drifted" -gt 0 ]]; then
        verdict="$drifted resource(s) drifted" cls=bad
    else
        verdict="The system matches the configuration" cls=good
    fi
    cat <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>confman drift report: $(html_escape "$(_report_host)")</title>
<style>
  body { font-family: system-ui, -apple-system, "Segoe UI", sans-serif; margin: 2rem auto; max-width: 70rem; padding: 0 1rem; color: #1f2328; background: #f6f8fa; }
  h1 { font-size: 1.5rem; margin-bottom: .25rem; }
  .meta { color: #59636e; margin-bottom: 1.5rem; }
  .cards { display: flex; gap: 1rem; margin-bottom: 1.5rem; flex-wrap: wrap; }
  .card { background: #fff; border: 1px solid #d1d9e0; border-radius: 8px; padding: 1rem 1.5rem; min-width: 9rem; }
  .card b { display: block; font-size: 2rem; }
  .verdict { padding: .75rem 1rem; border-radius: 8px; margin-bottom: 1.5rem; font-weight: 600; }
  .verdict.good { background: #dafbe1; color: #116329; }
  .verdict.bad  { background: #ffebe9; color: #a40e26; }
  table { width: 100%; border-collapse: collapse; background: #fff; border: 1px solid #d1d9e0; border-radius: 8px; overflow: hidden; }
  th, td { text-align: left; padding: .6rem .8rem; border-bottom: 1px solid #d1d9e0; vertical-align: top; }
  th { background: #f0f3f6; }
  td.res { font-family: ui-monospace, Consolas, monospace; }
  td.status.OK { color: #116329; font-weight: 700; }
  td.status.DRIFT { color: #a40e26; font-weight: 700; }
  tr.DRIFT td { background: #fff8f8; }
  pre { margin: .5rem 0 0; padding: .5rem; background: #f6f8fa; border-radius: 6px; font-size: .85rem; overflow-x: auto; }
</style>
</head>
<body>
<h1>Configuration Drift Report</h1>
<div class="meta">Host <b>$(html_escape "$(_report_host)")</b> &middot; config <code>$(html_escape "${CONFIG_FILE:-}")</code> &middot; $(date '+%Y-%m-%d %H:%M:%S')</div>
<div class="cards">
  <div class="card"><b>$n</b>checked</div>
  <div class="card"><b>$((n - drifted))</b>compliant</div>
  <div class="card"><b>$drifted</b>drifted</div>
</div>
<div class="verdict $cls">$verdict</div>
<table>
<thead><tr><th>Resource</th><th>Expected</th><th>Actual</th><th>Status</th></tr></thead>
<tbody>
EOF
    for ((i = 0; i < n; i++)); do
        printf '<tr class="%s"><td class="res">%s</td><td>%s</td><td>%s' \
            "${DRIFT_STATUS[i]}" "$(html_escape "${DRIFT_RESOURCE[i]}")" \
            "$(html_escape "${DRIFT_EXPECTED[i]}")" "$(html_escape "${DRIFT_ACTUAL[i]}")"
        if [[ -n "${DRIFT_DETAIL[i]}" ]]; then
            printf '<pre>%s</pre>' "$(html_escape "${DRIFT_DETAIL[i]}")"
        fi
        printf '</td><td class="status %s">%s</td></tr>\n' "${DRIFT_STATUS[i]}" "${DRIFT_STATUS[i]}"
    done
    cat <<EOF
</tbody>
</table>
<p class="meta">Generated by confman. Fix drift with: <code>sudo ./confman.sh apply $(html_escape "${CONFIG_FILE:-}")</code></p>
</body>
</html>
EOF
}

# --------------------------------------------------------------------------
# drift_report [FILE] [FORMAT]: print the report to the terminal and, if FILE
# is given, save it there in FORMAT (text, json or html).
# --------------------------------------------------------------------------
drift_report() {
    local file="${1:-}" format="${2:-text}"
    local use_colour=0
    [[ -n "$C_RESET" ]] && use_colour=1

    if [[ "${QUIET:-0}" -eq 1 ]]; then
        _drift_render_short
    else
        echo
        _drift_render_text "$use_colour"
    fi

    if [[ -n "$file" ]]; then
        local ok=0
        if mkdir -p "$(dirname "$file")" 2>/dev/null; then
            case "$format" in
                json) _drift_render_json  > "$file" 2>/dev/null && ok=1 ;;
                html) _drift_render_html  > "$file" 2>/dev/null && ok=1 ;;
                *)    _drift_render_text 0 > "$file" 2>/dev/null && ok=1 ;;
            esac
        fi
        if [[ "$ok" -eq 1 ]]; then
            [[ "${QUIET:-0}" -eq 1 ]] || echo
            log_info "Report saved to $file"
        else
            log_warn "Could not save the report to $file"
        fi
    fi
    _log_to_file "INFO" "drift check: ${#DRIFT_RESOURCE[@]} checked, $(drift_count) drifted"
}
