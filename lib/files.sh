#!/usr/bin/env bash
# lib/files.sh: the 'files' section.
#
#   files:
#     - path: /etc/motd                 (required) absolute path
#       content: "Line one\nLine two"   whole file content (\n = new line)
#       line: "max_connections=100"     a line that must be in the file
#       mode: 644                       permissions (octal)
#       owner: root  or  root:root      owner, optionally with group
#       state: absent                   delete the file instead
#
# Use either 'content' (confman owns the whole file) or 'line' (confman
# only makes sure one line is present). A missing file is created from
# 'content' or 'line', with its parent folders. Before a file's text is
# changed, a copy is saved with backup_file.

# ---- Desired state (filled by _file_read_config) ----
F_PATH=""
F_HAS_CONTENT=0
F_CONTENT=""
F_HAS_LINE=0
F_LINE=""
F_MODE=""
F_OWNER=""

# ---- Current state (filled by _file_read_state) ----
F_EXISTS=0
F_ACT_MODE=""
F_ACT_OWNER=""

# ---- Differences (filled by _file_compare) ----
D_CONTENT=0
D_LINE=0
D_MODE=0
D_OWNER=0

# _norm_mode MODE: "0644" -> "644", so modes compare as numbers.
_norm_mode() { printf '%o' "$((8#$1))"; }

# _sha8 FILE|-: first 8 characters of the SHA-256 of a file (or stdin).
_sha8() { sha256sum "$1" | cut -c1-8; }

# _file_read_config INDEX: load files[INDEX] from the config.
_file_read_config() {
    local i="$1"
    F_PATH=$(cfg_get files "$i" path)
    F_HAS_CONTENT=0 F_HAS_LINE=0
    if cfg_has files "$i" content; then
        F_HAS_CONTENT=1
        F_CONTENT=$(cfg_get files "$i" content)
        F_CONTENT="${F_CONTENT//\\n/$'\n'}"     # "\n" in the config = new line
    fi
    if cfg_has files "$i" line; then
        F_HAS_LINE=1
        F_LINE=$(cfg_get files "$i" line)
    fi
    F_MODE=$(cfg_get files "$i" mode)
    F_OWNER=$(cfg_get files "$i" owner)
}

# _file_read_state: look at the file on disk.
_file_read_state() {
    F_EXISTS=0 F_ACT_MODE="" F_ACT_OWNER=""
    [[ -f "$F_PATH" ]] || return 0
    F_EXISTS=1
    F_ACT_MODE=$(stat -c '%a' "$F_PATH")
    if [[ "$F_OWNER" == *:* ]]; then
        F_ACT_OWNER=$(stat -c '%U:%G' "$F_PATH")
    else
        F_ACT_OWNER=$(stat -c '%U' "$F_PATH")
    fi
}

# _content_matches: true if the file holds exactly F_CONTENT (plus a final new line).
_content_matches() {
    printf '%s\n' "$F_CONTENT" | cmp -s - "$F_PATH"
}

# _line_present: true if F_LINE is a whole line of the file.
_line_present() {
    grep -qxF -- "$F_LINE" "$F_PATH" 2>/dev/null
}

# _file_compare: fill D_* from desired vs. current state.
_file_compare() {
    D_CONTENT=0 D_LINE=0 D_MODE=0 D_OWNER=0
    if [[ "$F_EXISTS" -eq 0 ]]; then
        [[ "$F_HAS_CONTENT" -eq 1 ]] && D_CONTENT=1
        [[ "$F_HAS_LINE" -eq 1 ]] && D_LINE=1
        [[ -n "$F_MODE" ]] && D_MODE=1
        [[ -n "$F_OWNER" ]] && D_OWNER=1
        return 0
    fi
    if [[ "$F_HAS_CONTENT" -eq 1 ]] && ! _content_matches; then D_CONTENT=1; fi
    if [[ "$F_HAS_LINE" -eq 1 ]] && ! _line_present; then D_LINE=1; fi
    if [[ -n "$F_MODE" && "$(_norm_mode "$F_MODE")" != "$(_norm_mode "$F_ACT_MODE")" ]]; then D_MODE=1; fi
    if [[ -n "$F_OWNER" && "$F_OWNER" != "$F_ACT_OWNER" ]]; then D_OWNER=1; fi
    return 0
}

# _content_diff: unified diff from the wanted text to the file on disk.
_content_diff() {
    local want
    want=$(mktemp) || return 0
    printf '%s\n' "$F_CONTENT" > "$want"
    diff -u --label "wanted (config)" --label "actual ($F_PATH)" "$want" "$F_PATH" 2>/dev/null | head -n 30
    rm -f "$want"
}

_file_has_drift() {
    [[ "$D_CONTENT" -eq 1 || "$D_LINE" -eq 1 || "$D_MODE" -eq 1 || "$D_OWNER" -eq 1 ]]
}

# _file_write_content PATH CONTENT: replace the file's text safely: write a
# temp file in the same folder, then rename it over the old one.
_file_write_content() {
    local path="$1" content="$2" dir tmp
    dir=$(dirname "$path")
    mkdir -p "$dir" || return 1
    tmp=$(mktemp "$dir/.confman-file.XXXXXX") || return 1
    if [[ -f "$path" ]]; then
        backup_file "$path" || { rm -f "$tmp"; return 1; }
        cp -p "$path" "$tmp"            # keep mode and owner of the old file
    else
        chmod 644 "$tmp"                # mktemp makes 600; use the usual default
        mark_created "$path"
    fi
    if ! printf '%s\n' "$content" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    mv -f "$tmp" "$path"
}

# _file_append_line PATH LINE: add LINE at the end of the file (creating it).
_file_append_line() {
    local path="$1" line="$2"
    mkdir -p "$(dirname "$path")" || return 1
    if [[ -f "$path" ]]; then
        backup_file "$path" || return 1
        # Make sure the file ends with a new line before appending.
        if [[ -s "$path" && "$(tail -c1 "$path" | wc -l)" -eq 0 ]]; then
            printf '\n' >> "$path" || return 1
        fi
        printf '%s\n' "$line" >> "$path"
    else
        mark_created "$path"
        printf '%s\n' "$line" > "$path" && chmod 644 "$path"
    fi
}

# _file_remove PATH: back the file up, then delete it.
_file_remove() {
    backup_file "$1" || return 1
    rm -f "$1"
}

# _ensure_file_absent: delete the file if it exists.
_ensure_file_absent() {
    local path="$F_PATH"
    if [[ -d "$path" ]]; then
        result_failed "file $path is a directory; confman only removes files"
    elif [[ ! -e "$path" && ! -L "$path" ]]; then
        result_ok "file $path is already absent"
    elif run_cmd _file_remove "$path"; then
        record_changed_path "$path"
        result_changed "file $path $(would "removed") (backup in $BACKUP_DIR)"
    else
        result_failed "file $path could not be removed"
    fi
}

# --------------------------------------------------------------------------
# ensure_file INDEX: make files[INDEX] match the config.
# --------------------------------------------------------------------------
ensure_file() {
    _file_read_config "$1"
    if [[ "$(cfg_state files "$1")" == absent ]]; then
        _ensure_file_absent
        return 0
    fi
    _file_read_state
    _file_compare

    local path="$F_PATH" changes=() failed=0 was_missing=$((1 - F_EXISTS))

    if [[ "$F_EXISTS" -eq 0 && "$F_HAS_CONTENT" -eq 0 && "$F_HAS_LINE" -eq 0 ]]; then
        result_failed "file $path does not exist (add 'content' or 'line' to create it)"
        return 0
    fi
    if ! _file_has_drift; then
        result_ok "file $path is already correct"
        return 0
    fi

    # 1. The text of the file.
    if [[ "$D_CONTENT" -eq 1 ]]; then
        if run_cmd _file_write_content "$path" "$F_CONTENT"; then
            if [[ "$was_missing" -eq 1 ]]; then changes+=("created with content"); else changes+=("content replaced"); fi
        else
            failed=1
        fi
    elif [[ "$D_LINE" -eq 1 ]]; then
        if run_cmd _file_append_line "$path" "$F_LINE"; then
            if [[ "$was_missing" -eq 1 ]]; then changes+=("created with line \"$F_LINE\""); else changes+=("line \"$F_LINE\" added"); fi
        else
            failed=1
        fi
    fi

    # 2. Permissions and owner. A new file was just created, so look again.
    if [[ "$DRY_RUN" -eq 1 && "$was_missing" -eq 1 ]]; then
        [[ -n "$F_MODE" ]] && changes+=("mode $F_MODE")
        [[ -n "$F_OWNER" ]] && changes+=("owner $F_OWNER")
    elif [[ "$failed" -eq 0 ]]; then
        _file_read_state
        _file_compare
        if [[ "$D_MODE" -eq 1 ]]; then
            if run_cmd chmod "$F_MODE" "$path"; then
                changes+=("mode ${F_ACT_MODE:-none} -> $F_MODE")
            else
                failed=1
            fi
        fi
        if [[ "$D_OWNER" -eq 1 ]]; then
            if run_cmd chown "$F_OWNER" "$path"; then
                changes+=("owner ${F_ACT_OWNER:-none} -> $F_OWNER")
            else
                failed=1
            fi
        fi
    fi

    local summary
    summary=$(join_by "; " "${changes[@]}")
    [[ ${#changes[@]} -gt 0 ]] && record_changed_path "$path"
    if [[ "$failed" -eq 1 ]]; then
        result_failed "file $path not fully updated${summary:+ (done: $summary)}"
    else
        result_changed "file $path $(would "updated"): $summary"
    fi
}

# _file_describe_wanted / _file_describe_actual: text for the drift report.
_file_describe_wanted() {
    local parts=()
    [[ "$F_HAS_CONTENT" -eq 1 ]] && parts+=("content sha256:$(printf '%s\n' "$F_CONTENT" | _sha8 -)")
    [[ "$F_HAS_LINE" -eq 1 ]] && parts+=("has line \"$F_LINE\"")
    [[ -n "$F_MODE" ]] && parts+=("mode $F_MODE")
    [[ -n "$F_OWNER" ]] && parts+=("owner $F_OWNER")
    join_by ", " "${parts[@]}"
}

_file_describe_actual() {
    if [[ "$F_EXISTS" -eq 0 ]]; then
        printf 'file missing'
        return
    fi
    local parts=()
    [[ "$F_HAS_CONTENT" -eq 1 ]] && parts+=("content sha256:$(_sha8 "$F_PATH")")
    if [[ "$F_HAS_LINE" -eq 1 ]]; then
        if [[ "$D_LINE" -eq 1 ]]; then parts+=("line missing"); else parts+=("has line \"$F_LINE\""); fi
    fi
    [[ -n "$F_MODE" ]] && parts+=("mode $F_ACT_MODE")
    [[ -n "$F_OWNER" ]] && parts+=("owner $F_ACT_OWNER")
    join_by ", " "${parts[@]}"
}

# --------------------------------------------------------------------------
# check_file INDEX: record whether files[INDEX] has drifted. Changes nothing.
# --------------------------------------------------------------------------
check_file() {
    _file_read_config "$1"

    if [[ "$(cfg_state files "$1")" == absent ]]; then
        if [[ -e "$F_PATH" || -L "$F_PATH" ]]; then
            drift_found "file:$F_PATH" "absent" "present"
        else
            drift_ok "file:$F_PATH" "absent"
        fi
        return 0
    fi

    _file_read_state
    _file_compare

    local wanted actual detail=""
    wanted=$(_file_describe_wanted)
    actual=$(_file_describe_actual)
    # For changed text, show which lines differ (first 30 lines of the diff).
    if [[ "$D_CONTENT" -eq 1 && "$F_EXISTS" -eq 1 ]]; then
        detail=$(_content_diff)
    fi
    if _file_has_drift; then
        drift_found "file:$F_PATH" "$wanted" "$actual" "$detail"
    else
        drift_ok "file:$F_PATH" "$wanted" "$actual"
    fi
}

apply_files() {
    local i n
    n=$(cfg_count files)
    [[ "$n" -eq 0 ]] && return 0
    log_section "Files ($n)"
    for ((i = 0; i < n; i++)); do
        ensure_file "$i"
    done
}

check_files() {
    local i n
    n=$(cfg_count files)
    for ((i = 0; i < n; i++)); do
        check_file "$i"
    done
}
