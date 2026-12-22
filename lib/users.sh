#!/usr/bin/env bash
# lib/users.sh: the 'users' section.
#
#   users:
#     - name: alice          (required) login name
#       shell: /bin/bash     (optional) login shell
#       home: /home/alice    (optional) home directory
#       groups: sudo,docker  (optional) extra groups the user must be in
#       state: absent        (optional) remove the user instead (home is kept)
#
# Groups are additive: confman adds missing groups but never removes a user
# from groups that are not listed. Missing groups are created.
#
# For safety, 'state: absent' never removes root, system accounts (UID below
# 1000) or the user who ran sudo.
#
# ensure_user and check_user both work out the differences with
# _user_compare, so 'apply' and 'check' always agree.

# ---- Current state of one user (filled by _user_read_state) ----
U_EXISTS=0
U_UID=""
U_SHELL=""
U_HOME=""
U_GROUPS=()

# ---- Desired state of one user (filled by _user_read_config) ----
W_NAME=""
W_SHELL=""
W_HOME=""
W_GROUPS=()

# ---- Differences (filled by _user_compare) ----
D_SHELL=0
D_HOME=0
D_MISSING_GROUPS=()

# _user_read_config INDEX: load users[INDEX] from the config.
_user_read_config() {
    local i="$1" groups
    W_NAME=$(cfg_get users "$i" name)
    W_SHELL=$(cfg_get users "$i" shell)
    W_HOME=$(cfg_get users "$i" home)
    groups=$(cfg_get users "$i" groups)
    W_GROUPS=()
    if [[ -n "$groups" ]]; then
        IFS=',' read -r -a W_GROUPS <<< "$groups"
    fi
}

# _user_read_state NAME: look the user up on the system.
_user_read_state() {
    local name="$1" entry=""
    U_EXISTS=0 U_UID="" U_SHELL="" U_HOME="" U_GROUPS=()

    entry=$(getent passwd "$name" 2>/dev/null) || entry=""
    [[ -z "$entry" ]] && return 0

    U_EXISTS=1
    # passwd fields: name:password:uid:gid:gecos:home:shell
    IFS=':' read -r _ _ U_UID _ _ U_HOME U_SHELL <<< "$entry"
    read -r -a U_GROUPS <<< "$(id -nG "$name" 2>/dev/null || true)"
}

# _user_compare: compare desired (W_*) with actual (U_*); fill D_*.
_user_compare() {
    local g
    D_SHELL=0 D_HOME=0 D_MISSING_GROUPS=()
    [[ -n "$W_SHELL" && "$W_SHELL" != "$U_SHELL" ]] && D_SHELL=1
    [[ -n "$W_HOME" && "$W_HOME" != "$U_HOME" ]] && D_HOME=1
    for g in "${W_GROUPS[@]}"; do
        in_list "$g" "${U_GROUPS[@]}" || D_MISSING_GROUPS+=("$g")
    done
    return 0
}

# _user_describe_wanted: e.g. "present, shell /bin/bash, in groups sudo".
_user_describe_wanted() {
    local s="present"
    [[ -n "$W_SHELL" ]] && s+=", shell $W_SHELL"
    [[ -n "$W_HOME" ]] && s+=", home $W_HOME"
    [[ ${#W_GROUPS[@]} -gt 0 ]] && s+=", in groups ${W_GROUPS[*]}"
    printf '%s' "$s"
}

# _user_describe_actual: the same attributes as they are on the system.
_user_describe_actual() {
    if [[ "$U_EXISTS" -eq 0 ]]; then
        printf 'absent'
        return
    fi
    local s="present"
    [[ -n "$W_SHELL" ]] && s+=", shell ${U_SHELL:-none}"
    [[ -n "$W_HOME" ]] && s+=", home ${U_HOME:-none}"
    if [[ ${#W_GROUPS[@]} -gt 0 ]]; then
        if [[ ${#D_MISSING_GROUPS[@]} -gt 0 ]]; then
            s+=", not in groups ${D_MISSING_GROUPS[*]}"
        else
            s+=", in groups ${W_GROUPS[*]}"
        fi
    fi
    printf '%s' "$s"
}

# _ensure_groups_exist: create any listed group that does not exist yet.
# Returns 1 if a group could not be created.
_ensure_groups_exist() {
    local g rc=0
    for g in "${W_GROUPS[@]}"; do
        if ! getent group "$g" >/dev/null 2>&1; then
            if run_cmd groupadd "$g"; then
                log_changed "group $g $(would "created")"
            else
                rc=1
            fi
        fi
    done
    return "$rc"
}

# --------------------------------------------------------------------------
# ensure_user INDEX: make users[INDEX] match the config.
# --------------------------------------------------------------------------
# _user_removal_blocked: print why the user must not be removed, if so.
_user_removal_blocked() {
    if [[ "$W_NAME" == root || "$U_UID" == 0 ]]; then
        printf 'it is root'
    elif [[ "$U_UID" =~ ^[0-9]+$ && "$U_UID" -lt 1000 ]]; then
        printf 'it is a system account (UID %s)' "$U_UID"
    elif [[ -n "${SUDO_USER:-}" && "$W_NAME" == "$SUDO_USER" ]]; then
        printf 'it is the user running confman'
    fi
}

# _ensure_user_absent: remove the user if it exists.
_ensure_user_absent() {
    local name="$W_NAME" reason
    _user_read_state "$name"
    if [[ "$U_EXISTS" -eq 0 ]]; then
        result_ok "user $name is already absent"
        return 0
    fi
    reason=$(_user_removal_blocked)
    if [[ -n "$reason" ]]; then
        result_failed "user $name not removed: $reason"
        return 0
    fi
    if run_cmd userdel "$name"; then
        result_changed "user $name $(would "removed") (home folder ${U_HOME:-none} kept)"
    else
        result_failed "user $name could not be removed (is the user logged in?)"
    fi
}

ensure_user() {
    _user_read_config "$1"
    if [[ "$(cfg_state users "$1")" == absent ]]; then
        _ensure_user_absent
        return 0
    fi
    local name="$W_NAME" args=() changes=() failed=0 joined

    if [[ -n "$W_SHELL" && ! -x "$W_SHELL" ]]; then
        result_failed "user $name: shell $W_SHELL is not installed on this system"
        return 0
    fi

    _user_read_state "$name"
    _user_compare

    if [[ "$U_EXISTS" -eq 1 && "$D_SHELL" -eq 0 && "$D_HOME" -eq 0 && ${#D_MISSING_GROUPS[@]} -eq 0 ]]; then
        result_ok "user $name is already correct"
        return 0
    fi

    _ensure_groups_exist || failed=1

    if [[ "$U_EXISTS" -eq 0 ]]; then
        args=(-m)
        [[ -n "$W_SHELL" ]] && args+=(-s "$W_SHELL")
        [[ -n "$W_HOME" ]] && args+=(-d "$W_HOME")
        if [[ ${#W_GROUPS[@]} -gt 0 ]]; then
            joined=$(IFS=','; printf '%s' "${W_GROUPS[*]}")
            args+=(-G "$joined")
        fi
        if run_cmd useradd "${args[@]}" "$name"; then
            result_changed "user $name $(would "created") ($(_user_describe_wanted))"
        else
            result_failed "user $name could not be created"
        fi
        return 0
    fi

    # The user exists but differs: fix each difference.
    if [[ "$D_SHELL" -eq 1 ]]; then
        if run_cmd usermod -s "$W_SHELL" "$name"; then
            changes+=("shell ${U_SHELL:-none} -> $W_SHELL")
        else
            failed=1
        fi
    fi
    if [[ "$D_HOME" -eq 1 ]]; then
        if run_cmd usermod -d "$W_HOME" -m "$name"; then
            changes+=("home ${U_HOME:-none} -> $W_HOME")
        else
            failed=1
        fi
    fi
    if [[ ${#D_MISSING_GROUPS[@]} -gt 0 ]]; then
        joined=$(IFS=','; printf '%s' "${D_MISSING_GROUPS[*]}")
        if run_cmd usermod -aG "$joined" "$name"; then
            changes+=("added to groups ${D_MISSING_GROUPS[*]}")
        else
            failed=1
        fi
    fi

    local summary
    summary=$(join_by "; " "${changes[@]}")
    if [[ "$failed" -eq 1 ]]; then
        result_failed "user $name only partly updated${summary:+: $summary}"
    else
        result_changed "user $name $(would "updated"): $summary"
    fi
}

# --------------------------------------------------------------------------
# check_user INDEX: record whether users[INDEX] has drifted. Changes nothing.
# --------------------------------------------------------------------------
check_user() {
    _user_read_config "$1"
    _user_read_state "$W_NAME"

    if [[ "$(cfg_state users "$1")" == absent ]]; then
        if [[ "$U_EXISTS" -eq 1 ]]; then
            drift_found "user:$W_NAME" "absent" "present"
        else
            drift_ok "user:$W_NAME" "absent"
        fi
        return 0
    fi

    _user_compare

    local wanted actual
    wanted=$(_user_describe_wanted)
    actual=$(_user_describe_actual)

    if [[ "$U_EXISTS" -eq 1 && "$D_SHELL" -eq 0 && "$D_HOME" -eq 0 && ${#D_MISSING_GROUPS[@]} -eq 0 ]]; then
        drift_ok "user:$W_NAME" "$wanted" "$actual"
    else
        drift_found "user:$W_NAME" "$wanted" "$actual"
    fi
}

# apply_users / check_users: run over every user in the config.
apply_users() {
    local i n
    n=$(cfg_count users)
    [[ "$n" -eq 0 ]] && return 0
    log_section "Users ($n)"
    for ((i = 0; i < n; i++)); do
        ensure_user "$i"
    done
}

check_users() {
    local i n
    n=$(cfg_count users)
    for ((i = 0; i < n; i++)); do
        check_user "$i"
    done
}
