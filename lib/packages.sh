#!/usr/bin/env bash
# lib/packages.sh: the 'packages' section.
#
#   packages:
#     - name: curl           (required) package name
#       state: absent        (optional) remove the package instead
#
# Supports apt (Ubuntu, Debian) and dnf/yum (Fedora, RHEL). Only packages
# listed with 'state: absent' are ever removed. 'apt-get update' runs once,
# before the first install of a run.

PKG_MANAGER=""      # apt, dnf, yum or none (set by detect_pkg_manager)
APT_UPDATED=0

# detect_pkg_manager: work out which package manager this system uses.
detect_pkg_manager() {
    [[ -n "$PKG_MANAGER" ]] && return 0
    if command -v apt-get >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then
        PKG_MANAGER=apt
    elif command -v dnf >/dev/null 2>&1; then
        PKG_MANAGER=dnf
    elif command -v yum >/dev/null 2>&1; then
        PKG_MANAGER=yum
    else
        PKG_MANAGER=none
    fi
    log_debug "package manager: $PKG_MANAGER"
}

# pkg_installed NAME: true if the package is installed.
pkg_installed() {
    case "$PKG_MANAGER" in
        apt)     dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "ok installed" ;;
        dnf|yum) rpm -q "$1" >/dev/null 2>&1 ;;
        *)       return 1 ;;
    esac
}

# _pkg_install NAME: install one package (through run_cmd).
_pkg_install() {
    local name="$1"
    case "$PKG_MANAGER" in
        apt)
            export DEBIAN_FRONTEND=noninteractive      # never stop to ask questions
            if [[ "$APT_UPDATED" -eq 0 ]]; then
                APT_UPDATED=1
                log_info "Refreshing the package list (apt-get update)..."
                run_cmd apt-get update -qq || log_warn "apt-get update failed; trying to install anyway"
            fi
            run_cmd apt-get install -y -qq "$name"
            ;;
        dnf|yum)
            run_cmd "$PKG_MANAGER" install -y -q "$name"
            ;;
        *)
            return 1
            ;;
    esac
}

# _pkg_remove NAME: remove one package (through run_cmd).
_pkg_remove() {
    case "$PKG_MANAGER" in
        apt)     export DEBIAN_FRONTEND=noninteractive
                 run_cmd apt-get remove -y -qq "$1" ;;
        dnf|yum) run_cmd "$PKG_MANAGER" remove -y -q "$1" ;;
        *)       return 1 ;;
    esac
}

# --------------------------------------------------------------------------
# ensure_package INDEX: install packages[INDEX] if it is missing.
# --------------------------------------------------------------------------
ensure_package() {
    local name
    name=$(cfg_get packages "$1" name)
    detect_pkg_manager

    if [[ "$PKG_MANAGER" == none ]]; then
        result_failed "package $name: no supported package manager (apt, dnf, yum) found"
        return 0
    fi
    if [[ "$(cfg_state packages "$1")" == absent ]]; then
        if ! pkg_installed "$name"; then
            result_ok "package $name is already absent"
        elif _pkg_remove "$name"; then
            result_changed "package $name $(would "removed")"
        else
            result_failed "package $name could not be removed"
        fi
        return 0
    fi
    if pkg_installed "$name"; then
        result_ok "package $name is already installed"
        return 0
    fi
    if _pkg_install "$name"; then
        result_changed "package $name $(would "installed")"
    else
        result_failed "package $name could not be installed (check the name and your internet connection)"
    fi
}

# --------------------------------------------------------------------------
# check_package INDEX: record whether packages[INDEX] is installed.
# --------------------------------------------------------------------------
check_package() {
    local name
    name=$(cfg_get packages "$1" name)
    detect_pkg_manager

    if [[ "$PKG_MANAGER" == none ]]; then
        drift_found "package:$name" "$( [[ "$(cfg_state packages "$1")" == absent ]] && echo "not installed" || echo installed)" \
            "cannot check: no supported package manager"
    elif [[ "$(cfg_state packages "$1")" == absent ]]; then
        if pkg_installed "$name"; then
            drift_found "package:$name" "not installed" "installed"
        else
            drift_ok "package:$name" "not installed"
        fi
    elif pkg_installed "$name"; then
        drift_ok "package:$name" "installed"
    else
        drift_found "package:$name" "installed" "not installed"
    fi
}

apply_packages() {
    local i n
    n=$(cfg_count packages)
    [[ "$n" -eq 0 ]] && return 0
    detect_pkg_manager
    log_section "Packages ($n) via $PKG_MANAGER"
    for ((i = 0; i < n; i++)); do
        ensure_package "$i"
    done
}

check_packages() {
    local i n
    n=$(cfg_count packages)
    for ((i = 0; i < n; i++)); do
        check_package "$i"
    done
}
