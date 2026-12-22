#!/usr/bin/env bash
# lib/env.sh: the 'env' section.
#
#   env:
#     - key: APP_ENV         (required) variable name
#       value: production    (required) value; may be empty, no double quotes
#       state: absent        (optional) remove the variable instead (no value)
#
# Variables are stored system-wide in /etc/environment as KEY="value".
# That file is read at login (by pam_env), so new values apply to new login
# sessions. Duplicate lines for the same key are merged into one.

ENV_FILE="${ENV_FILE:-/etc/environment}"

# ---- Current state of one variable (filled by _env_read_state) ----
E_COUNT=0       # how many lines set the key
E_VALUE=""      # value of the first such line, quotes removed

# _env_read_state KEY: look KEY up in $ENV_FILE.
_env_read_state() {
    local key="$1" line raw
    E_COUNT=0 E_VALUE=""
    [[ -r "$ENV_FILE" ]] || return 0

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" =~ ^[[:space:]]*${key}=(.*)$ ]]; then
            E_COUNT=$((E_COUNT + 1))
            if [[ "$E_COUNT" -eq 1 ]]; then
                raw="${BASH_REMATCH[1]}"
                if [[ "$raw" =~ ^\"(.*)\"$ || "$raw" =~ ^\'(.*)\'$ ]]; then
                    raw="${BASH_REMATCH[1]}"
                fi
                E_VALUE="$raw"
            fi
        fi
    done < "$ENV_FILE"
}

# _env_write KEY VALUE: set KEY="VALUE" in $ENV_FILE, replacing every old
# line for KEY. Writes a temp file and renames it, so the file is never left
# half-written. Run through run_cmd (skipped in a dry run).
_env_write() {
    local key="$1" value="$2" file="$ENV_FILE" dir tmp
    local newline="$key=\"$value\""
    dir=$(dirname "$file")
    mkdir -p "$dir"
    tmp=$(mktemp "$dir/.confman-env.XXXXXX") || return 1

    if [[ -f "$file" ]]; then
        backup_file "$file" || { rm -f "$tmp"; return 1; }
        cp -p "$file" "$tmp"                    # keep mode and owner
        if ! awk -v k="$key" -v nl="$newline" '
                $0 ~ "^[ \t]*" k "=" { if (!done) { print nl; done = 1 }; next }
                { print }
                END { if (!done) print nl }' "$file" > "$tmp"; then
            rm -f "$tmp"
            return 1
        fi
    else
        printf '%s\n' "$newline" > "$tmp"
        chmod 644 "$tmp"
        mark_created "$file"
    fi
    mv -f "$tmp" "$file"
}

# _env_remove KEY: delete every line for KEY from $ENV_FILE (via temp file).
_env_remove() {
    local key="$1" file="$ENV_FILE" tmp
    tmp=$(mktemp "$(dirname "$file")/.confman-env.XXXXXX") || return 1
    backup_file "$file" || { rm -f "$tmp"; return 1; }
    cp -p "$file" "$tmp"
    if ! awk -v k="$key" '$0 !~ "^[ \t]*" k "=" { print }' "$file" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    mv -f "$tmp" "$file"
}

# --------------------------------------------------------------------------
# ensure_env INDEX: make env[INDEX] match the config.
# --------------------------------------------------------------------------
ensure_env() {
    local key value
    key=$(cfg_get env "$1" key)
    value=$(cfg_get env "$1" value)
    _env_read_state "$key"

    if [[ "$(cfg_state env "$1")" == absent ]]; then
        if [[ "$E_COUNT" -eq 0 ]]; then
            result_ok "env $key is already absent"
        elif run_cmd _env_remove "$key"; then
            result_changed "env $key $(would "removed")"
        else
            result_failed "env $key could not be removed from $ENV_FILE"
        fi
        return 0
    fi

    if [[ "$E_COUNT" -eq 1 && "$E_VALUE" == "$value" ]]; then
        result_ok "env $key is already \"$value\""
        return 0
    fi

    local what
    if [[ "$E_COUNT" -eq 0 ]]; then
        what="set to \"$value\""
    elif [[ "$E_VALUE" != "$value" ]]; then
        what="changed from \"$E_VALUE\" to \"$value\""
    else
        what="had $E_COUNT duplicate lines, merged into one"
    fi

    if run_cmd _env_write "$key" "$value"; then
        result_changed "env $key $(would "$what")"
    else
        result_failed "env $key could not be written to $ENV_FILE"
    fi
}

# --------------------------------------------------------------------------
# check_env INDEX: record whether env[INDEX] has drifted. Changes nothing.
# --------------------------------------------------------------------------
check_env() {
    local key value actual
    key=$(cfg_get env "$1" key)
    value=$(cfg_get env "$1" value)
    _env_read_state "$key"

    if [[ "$(cfg_state env "$1")" == absent ]]; then
        if [[ "$E_COUNT" -eq 0 ]]; then
            drift_ok "env:$key" "not set"
        else
            drift_found "env:$key" "not set" "\"$E_VALUE\""
        fi
        return 0
    fi

    case "$E_COUNT" in
        0) actual="not set" ;;
        1) actual="\"$E_VALUE\"" ;;
        *) actual="\"$E_VALUE\" (set $E_COUNT times)" ;;
    esac

    if [[ "$E_COUNT" -eq 1 && "$E_VALUE" == "$value" ]]; then
        drift_ok "env:$key" "\"$value\"" "$actual"
    else
        drift_found "env:$key" "\"$value\"" "$actual"
    fi
}

apply_env() {
    local i n
    n=$(cfg_count env)
    [[ "$n" -eq 0 ]] && return 0
    log_section "Environment variables ($n) in $ENV_FILE"
    for ((i = 0; i < n; i++)); do
        ensure_env "$i"
    done
}

check_envs() {
    local i n
    n=$(cfg_count env)
    for ((i = 0; i < n; i++)); do
        check_env "$i"
    done
}
