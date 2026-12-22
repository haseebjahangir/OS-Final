#!/usr/bin/env bash
# lib/parser.sh: reads confman's YAML-like config file.
#
# Supported format (a small, strict subset of YAML):
#
#   # comment                      <- comments and blank lines are ignored
#   users:                         <- a section: no indent, ends with ':'
#     - name: alice                <- '- ' starts a new item in the section
#       shell: /bin/bash           <- more fields of that item, lined up
#       groups: "sudo"                under the first key; quotes optional
#       state: absent              <- optional: remove the item instead
#
# After parse_config the data is in these global arrays:
#
#   CFG["users.0.name"]=alice      value of a field (section.index.field)
#   CFG_LINE["users.0.name"]=3     line number it came from (for messages)
#   CFG_COUNT["users"]=2           number of items in a section
#   CFG_ERRORS=( "line 7: ..." )   every problem found
#
# Later phases read the data with cfg_count, cfg_get and cfg_has.

# ---- The schema: which sections and fields are allowed ----

# Sections in the order they are applied.
readonly CFG_SECTION_ORDER=(users env packages files services)

# Allowed fields of each section; the first one is required and identifies the item.
declare -A CFG_FIELDS=(
    [users]="name shell groups home state"
    [env]="key value state"
    [packages]="name state"
    [files]="path content line mode owner state"
    [services]="name running enabled watch"
)

# Fields that make no sense with 'state: absent'.
declare -A CFG_PRESENT_ONLY=(
    [users]="shell groups home"
    [env]="value"
    [packages]=""
    [files]="content line mode owner"
)

# ---- Parsed data ----
declare -A CFG=()
declare -A CFG_LINE=()
declare -A CFG_COUNT=()
CFG_ERRORS=()

# ---- Patterns (kept in variables so [[ =~ ]] reads them literally) ----
readonly RE_SECTION='^([A-Za-z_][A-Za-z0-9_]*):[[:space:]]*(#.*)?$'
readonly RE_ITEM='^( +)- ([A-Za-z_][A-Za-z0-9_]*):(.*)$'
readonly RE_FIELD='^( +)([A-Za-z_][A-Za-z0-9_]*):(.*)$'
readonly RE_DQUOTED='^"([^"]*)"[[:space:]]*(#.*)?$'
readonly RE_SQUOTED="^'([^']*)'[[:space:]]*(#.*)?$"

# _cfg_error LINE MESSAGE: record a problem; LINE may be empty.
_cfg_error() {
    if [[ -n "$1" ]]; then
        CFG_ERRORS+=("line $1: $2")
    else
        CFG_ERRORS+=("$2")
    fi
}

# _trim STRING: print STRING without leading/trailing whitespace.
_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# _parse_value RAW LINENO: put the cleaned value in PARSED_VALUE; return 1
# (and record an error) if malformed. Handles "double" and 'single' quotes
# and trailing '# comments'. It sets a global instead of printing so that
# errors it records are not lost in a $(...) subshell.
PARSED_VALUE=""
_parse_value() {
    local raw lineno="$2"
    raw="$(_trim "$1")"
    PARSED_VALUE=""

    if [[ "$raw" == \"* ]]; then
        if [[ "$raw" =~ $RE_DQUOTED ]]; then
            PARSED_VALUE="${BASH_REMATCH[1]}"
            return 0
        fi
        _cfg_error "$lineno" "unterminated double quote or text after closing quote"
        return 1
    fi
    if [[ "$raw" == \'* ]]; then
        if [[ "$raw" =~ $RE_SQUOTED ]]; then
            PARSED_VALUE="${BASH_REMATCH[1]}"
            return 0
        fi
        _cfg_error "$lineno" "unterminated single quote or text after closing quote"
        return 1
    fi

    # Unquoted: a ' #' starts a comment.
    if [[ "$raw" == "#"* ]]; then
        raw=""
    else
        raw="${raw%%[[:space:]]#*}"
    fi
    PARSED_VALUE="$(_trim "$raw")"
}

# _is_allowed_field SECTION FIELD: true if FIELD belongs to SECTION.
_is_allowed_field() {
    local f
    for f in ${CFG_FIELDS[$1]}; do
        [[ "$f" == "$2" ]] && return 0
    done
    return 1
}

# _store_field SECTION INDEX FIELD RAWVALUE LINENO: check and save one field.
_store_field() {
    local section="$1" index="$2" field="$3" raw="$4" lineno="$5"
    local key="$section.$index.$field"

    if ! _is_allowed_field "$section" "$field"; then
        _cfg_error "$lineno" "unknown field '$field' in '$section' (allowed: ${CFG_FIELDS[$section]})"
        return
    fi
    if [[ -n "${CFG_LINE[$key]:-}" ]]; then
        _cfg_error "$lineno" "field '$field' given twice in the same item (first on line ${CFG_LINE[$key]})"
        return
    fi
    _parse_value "$raw" "$lineno" || return 0
    CFG["$key"]="$PARSED_VALUE"
    CFG_LINE["$key"]="$lineno"
}

# --------------------------------------------------------------------------
# parse_config FILE: read FILE into CFG. Returns 1 if there were syntax errors.
# --------------------------------------------------------------------------
parse_config() {
    local file="$1"
    local line lineno=0 section="" index=-1 field_indent=-1
    local -A seen_sections=()

    CFG=() CFG_LINE=() CFG_COUNT=() CFG_ERRORS=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$((lineno + 1))
        line="${line%$'\r'}"                     # tolerate Windows line endings

        # Blank lines and comments.
        [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue

        if [[ "$line" == *$'\t'* ]]; then
            _cfg_error "$lineno" "tab character found; indent with spaces only"
            continue
        fi

        # Section header: "users:"
        if [[ "$line" =~ $RE_SECTION ]]; then
            section="${BASH_REMATCH[1]}"
            index=-1
            field_indent=-1
            if [[ -z "${CFG_FIELDS[$section]:-}" ]]; then
                _cfg_error "$lineno" "unknown section '$section' (allowed: ${CFG_SECTION_ORDER[*]})"
                section="!invalid"
            elif [[ -n "${seen_sections[$section]:-}" ]]; then
                _cfg_error "$lineno" "section '$section' appears twice (first on line ${seen_sections[$section]})"
                section="!invalid"
            else
                seen_sections[$section]=$lineno
                CFG_COUNT[$section]=0
            fi
            continue
        fi

        # Top-level "key: value" is not a section.
        if [[ "$line" =~ ^[^[:space:]] ]]; then
            _cfg_error "$lineno" "expected a section header like 'users:', got: $line"
            continue
        fi

        # Indented lines need a section above them.
        if [[ -z "$section" ]]; then
            _cfg_error "$lineno" "indented line before any section header"
            continue
        fi
        [[ "$section" == "!invalid" ]] && continue   # already reported

        # New list item: "  - name: alice"
        if [[ "$line" =~ $RE_ITEM ]]; then
            index=${CFG_COUNT[$section]}
            CFG_COUNT[$section]=$((index + 1))
            field_indent=$(( ${#BASH_REMATCH[1]} + 2 ))
            CFG_LINE["$section.$index"]=$lineno
            _store_field "$section" "$index" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "$lineno"
            continue
        fi

        # More fields of the current item: "    shell: /bin/bash"
        if [[ "$line" =~ $RE_FIELD ]]; then
            if [[ "$index" -lt 0 ]]; then
                _cfg_error "$lineno" "field outside a list item; start the item with '- '"
            elif [[ ${#BASH_REMATCH[1]} -ne "$field_indent" ]]; then
                _cfg_error "$lineno" "bad indentation: expected $field_indent spaces, found ${#BASH_REMATCH[1]}"
            else
                _store_field "$section" "$index" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "$lineno"
            fi
            continue
        fi

        if [[ "$line" =~ ^[[:space:]]+- ]]; then
            _cfg_error "$lineno" "list item must look like '- key: value'"
        else
            _cfg_error "$lineno" "cannot understand line: $(_trim "$line")"
        fi
    done < "$file"

    [[ ${#CFG_ERRORS[@]} -eq 0 ]]
}

# --------------------------------------------------------------------------
# Accessors used by the rest of the tool.
# --------------------------------------------------------------------------

# cfg_count SECTION: number of items (0 if the section is absent).
cfg_count() { printf '%s' "${CFG_COUNT[$1]:-0}"; }

# cfg_get SECTION INDEX FIELD [DEFAULT]: a field's value, or DEFAULT.
cfg_get() { printf '%s' "${CFG[$1.$2.$3]-${4:-}}"; }

# cfg_has SECTION INDEX FIELD: true if the field was given (even if empty).
cfg_has() { [[ -n "${CFG_LINE[$1.$2.$3]:-}" ]]; }

# cfg_state SECTION INDEX: "present" (the default) or "absent".
cfg_state() { cfg_get "$1" "$2" state present; }

# _item_line SECTION INDEX: line number where the item starts.
_item_line() { printf '%s' "${CFG_LINE[$1.$2]:-}"; }

# _field_line SECTION INDEX FIELD: line of the field, or of the item.
_field_line() { printf '%s' "${CFG_LINE[$1.$2.$3]:-${CFG_LINE[$1.$2]:-}}"; }

# --------------------------------------------------------------------------
# validate_config: check the meaning of the parsed data (required fields,
# formats, duplicates). Returns 1 if anything is wrong.
# --------------------------------------------------------------------------
validate_config() {
    local section i n id_field id value line
    local -A seen=()

    for section in "${CFG_SECTION_ORDER[@]}"; do
        n=$(cfg_count "$section")
        id_field="${CFG_FIELDS[$section]%% *}"

        for ((i = 0; i < n; i++)); do
            line=$(_item_line "$section" "$i")

            # The identifying field is required and must be unique.
            id=$(cfg_get "$section" "$i" "$id_field")
            if [[ -z "$id" ]]; then
                _cfg_error "$line" "$section item has no '$id_field'"
                continue
            fi
            if [[ -n "${seen[$section.$id]:-}" ]]; then
                _cfg_error "$line" "duplicate $section entry '$id' (first on line ${seen[$section.$id]})"
            else
                seen[$section.$id]=$line
            fi

            # 'state: absent' items only need their name.
            if [[ "$section" != services ]] && ! _validate_state "$section" "$i" "$id"; then
                continue
            fi
            [[ "$(cfg_state "$section" "$i")" == absent ]] && continue

            case "$section" in
                users)    _validate_user "$i" "$id" ;;
                env)      _validate_env "$i" "$id" ;;
                packages) _validate_package "$i" "$id" ;;
                files)    _validate_file "$i" "$id" ;;
                services) _validate_service "$i" "$id" ;;
            esac
        done
    done

    [[ ${#CFG_ERRORS[@]} -eq 0 ]]
}

# _validate_state SECTION INDEX ID: check the 'state' field. Returns 1 if
# the item is invalid (so the other checks are skipped).
_validate_state() {
    local section="$1" i="$2" id="$3" state f bad=()
    cfg_has "$section" "$i" state || return 0
    state=$(cfg_get "$section" "$i" state)
    case "$state" in
        present) return 0 ;;
        absent)  ;;
        *)
            _cfg_error "$(_field_line "$section" "$i" state)" "state for '$id' must be 'present' or 'absent', got '$state'"
            return 1
            ;;
    esac
    for f in ${CFG_PRESENT_ONLY[$section]}; do
        cfg_has "$section" "$i" "$f" && bad+=("$f")
    done
    if [[ ${#bad[@]} -gt 0 ]]; then
        _cfg_error "$(_item_line "$section" "$i")" "'$id' has 'state: absent', so it cannot also set: ${bad[*]}"
        return 1
    fi
    _validate_name "$section" "$i" "$id"
}

# _validate_name SECTION INDEX ID: format of the identifying field.
_validate_name() {
    local section="$1" i="$2" id="$3"
    case "$section" in
        users)
            [[ "$id" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || _cfg_error "$(_field_line users "$i" name)" \
                "invalid user name '$id' (lowercase letters, digits, _ or -; max 32)" ;;
        env)
            [[ "$id" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || _cfg_error "$(_field_line env "$i" key)" \
                "invalid variable name '$id' (letters, digits and _, not starting with a digit)" ;;
        packages)
            [[ "$id" =~ ^[a-z0-9][a-z0-9.+-]*$ ]] || _cfg_error "$(_field_line packages "$i" name)" \
                "invalid package name '$id'" ;;
        files)
            [[ "$id" == /* ]] || _cfg_error "$(_field_line files "$i" path)" \
                "file path must be absolute, got '$id'" ;;
        services)
            [[ "$id" =~ ^[A-Za-z0-9@._-]+$ ]] || _cfg_error "$(_field_line services "$i" name)" \
                "invalid service name '$id'" ;;
    esac
    return 0
}

_validate_user() {
    local i="$1" name="$2" shell home groups
    _validate_name users "$i" "$name"
    shell=$(cfg_get users "$i" shell)
    if cfg_has users "$i" shell && [[ "$shell" != /* ]]; then
        _cfg_error "$(_field_line users "$i" shell)" "shell for '$name' must be an absolute path, got '$shell'"
    fi
    home=$(cfg_get users "$i" home)
    if cfg_has users "$i" home && [[ "$home" != /* ]]; then
        _cfg_error "$(_field_line users "$i" home)" "home for '$name' must be an absolute path, got '$home'"
    fi
    groups=$(cfg_get users "$i" groups)
    if cfg_has users "$i" groups && [[ ! "$groups" =~ ^[a-z_][a-z0-9_-]*(,[a-z_][a-z0-9_-]*)*$ ]]; then
        _cfg_error "$(_field_line users "$i" groups)" "groups for '$name' must be a comma-separated list like 'sudo,docker', got '$groups'"
    fi
}

_validate_env() {
    local i="$1" key="$2"
    _validate_name env "$i" "$key"
    if ! cfg_has env "$i" value; then
        _cfg_error "$(_item_line env "$i")" "env variable '$key' has no 'value'"
    elif [[ "$(cfg_get env "$i" value)" == *'"'* ]]; then
        _cfg_error "$(_field_line env "$i" value)" "value of '$key' cannot contain a double quote (\")"
    fi
}

_validate_package() {
    _validate_name packages "$1" "$2"
}

_validate_file() {
    local i="$1" path="$2" mode owner
    _validate_name files "$i" "$path"
    if cfg_has files "$i" content && cfg_has files "$i" line; then
        _cfg_error "$(_item_line files "$i")" "file '$path' has both 'content' and 'line'; use one"
    fi
    if ! cfg_has files "$i" content && ! cfg_has files "$i" line \
       && ! cfg_has files "$i" mode && ! cfg_has files "$i" owner; then
        _cfg_error "$(_item_line files "$i")" "file '$path' sets nothing; give content, line, mode or owner"
    fi
    mode=$(cfg_get files "$i" mode)
    if cfg_has files "$i" mode && [[ ! "$mode" =~ ^[0-7]{3,4}$ ]]; then
        _cfg_error "$(_field_line files "$i" mode)" "mode for '$path' must be octal like 644, got '$mode'"
    fi
    owner=$(cfg_get files "$i" owner)
    if cfg_has files "$i" owner && [[ ! "$owner" =~ ^[A-Za-z_][A-Za-z0-9._-]*(:[A-Za-z_][A-Za-z0-9._-]*)?$ ]]; then
        _cfg_error "$(_field_line files "$i" owner)" "owner for '$path' must look like 'user' or 'user:group', got '$owner'"
    fi
    if cfg_has files "$i" line && [[ -z "$(cfg_get files "$i" line)" ]]; then
        _cfg_error "$(_field_line files "$i" line)" "'line' for '$path' is empty"
    fi
}

_validate_service() {
    local i="$1" name="$2" f v p watch
    local -a _paths=()
    _validate_name services "$i" "$name"
    for f in running enabled; do
        if cfg_has services "$i" "$f"; then
            v=$(cfg_get services "$i" "$f")
            [[ "$v" == yes || "$v" == no ]] || _cfg_error "$(_field_line services "$i" "$f")" \
                "'$f' for service '$name' must be yes or no, got '$v'"
        fi
    done
    if ! cfg_has services "$i" running && ! cfg_has services "$i" enabled; then
        _cfg_error "$(_item_line services "$i")" "service '$name' sets nothing; give 'running' and/or 'enabled'"
    fi
    if cfg_has services "$i" watch; then
        watch=$(cfg_get services "$i" watch)
        IFS=',' read -r -a _paths <<< "$watch"
        for p in "${_paths[@]}"; do
            p=$(_trim "$p")
            [[ "$p" == /* ]] || _cfg_error "$(_field_line services "$i" watch)" \
                "'watch' for service '$name' must list absolute paths, got '$p'"
        done
    fi
}

# --------------------------------------------------------------------------
# load_config FILE: parse and validate FILE; on any error print every
# problem and exit with code 2.
# --------------------------------------------------------------------------
load_config() {
    local file="$1" err

    log_debug "Parsing $file"
    # Run both passes so every problem is reported in one go.
    parse_config "$file" || true
    validate_config || true

    if [[ ${#CFG_ERRORS[@]} -gt 0 ]]; then
        # Report in line order (sort -s keeps same-line messages in order).
        while IFS= read -r err; do
            log_error "$file: $err"
        done < <(printf '%s\n' "${CFG_ERRORS[@]}" | sort -s -t' ' -k2,2n)
        die "$EXIT_CONFIG" "Config is invalid: ${#CFG_ERRORS[@]} problem(s) found."
    fi
    log_debug "Parsed $file: $(cfg_summary)"
}

# cfg_summary: e.g. "2 users, 2 env vars, 3 packages, 2 files, 0 services".
cfg_summary() {
    printf '%s users, %s env vars, %s packages, %s files, %s services' \
        "$(cfg_count users)" "$(cfg_count env)" "$(cfg_count packages)" \
        "$(cfg_count files)" "$(cfg_count services)"
}

# cfg_dump: print every parsed item (used by validate --verbose).
cfg_dump() {
    local section i n f fields
    for section in "${CFG_SECTION_ORDER[@]}"; do
        n=$(cfg_count "$section")
        [[ "$n" -eq 0 ]] && continue
        printf '%s:\n' "$section"
        for ((i = 0; i < n; i++)); do
            fields=""
            for f in ${CFG_FIELDS[$section]}; do
                cfg_has "$section" "$i" "$f" && fields+=" $f=\"$(cfg_get "$section" "$i" "$f")\""
            done
            printf '  [%d] line %s:%s\n' "$i" "$(_item_line "$section" "$i")" "$fields"
        done
    done
}
