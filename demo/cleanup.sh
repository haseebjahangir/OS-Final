#!/usr/bin/env bash
# demo/cleanup.sh: undo what configs/config.yaml did to this machine.
#
# Removes users alice and bob (with their home folders), the group
# developers, APP_ENV and APP_PORT from /etc/environment, the folder
# /etc/confman-demo, and restores /etc/motd. Packages are kept unless you
# pass --packages (curl is often needed by other software).
#
# Usage: sudo bash demo/cleanup.sh [--yes] [--packages]

if [[ "$(id -u)" -ne 0 ]]; then
    echo "Run as root: sudo bash demo/cleanup.sh"
    exit 3
fi

YES=0
PACKAGES=0
for a in "$@"; do
    case "$a" in
        --yes|-y)  YES=1 ;;
        --packages) PACKAGES=1 ;;
        *) echo "Unknown option: $a"; exit 2 ;;
    esac
done

echo "This will remove from this machine:"
echo "  - users alice and bob, and their home folders"
echo "  - group developers"
echo "  - APP_ENV and APP_PORT from /etc/environment"
echo "  - the folder /etc/confman-demo"
echo "  - /etc/motd changes (the original is restored, or the file removed if confman created it)"
echo "  - confman cron jobs in /etc/cron.d"
[[ "$PACKAGES" -eq 1 ]] && echo "  - packages tree and htop (curl is kept)"
if [[ "$YES" -eq 0 ]]; then
    read -r -p "Continue? [y/N] " answer
    [[ "$answer" == [yY]* ]] || { echo "Nothing removed."; exit 0; }
fi

for u in alice bob; do
    if id "$u" >/dev/null 2>&1; then
        userdel -r "$u" >/dev/null 2>&1 && echo "removed user $u"
    fi
done
getent group developers >/dev/null && groupdel developers && echo "removed group developers"

sed -i '/^APP_ENV=/d; /^APP_PORT=/d' /etc/environment && echo "removed APP_ENV and APP_PORT"

rm -rf /etc/confman-demo /var/backups/confman/etc_confman-demo_app.conf.* && echo "removed /etc/confman-demo"

# /etc/motd: confman keeps the original as etc_motd.orig the first time it
# changes the file, or writes etc_motd.created if it made the file itself.
B=/var/backups/confman
if [[ -e "$B/etc_motd.created" ]]; then
    rm -f /etc/motd "$B/etc_motd.created" && echo "removed /etc/motd (confman created it)"
elif [[ -e "$B/etc_motd.orig" ]]; then
    cp -p "$B/etc_motd.orig" /etc/motd && rm -f "$B/etc_motd.orig" \
        && echo "restored the original /etc/motd"
else
    echo "left /etc/motd as it is (no record of its original)"
fi

if [[ "$PACKAGES" -eq 1 ]]; then
    DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq tree htop >/dev/null 2>&1 \
        && echo "removed packages tree and htop"
fi

if ls /etc/cron.d/confman-* >/dev/null 2>&1; then
    rm -f /etc/cron.d/confman-* && echo "removed confman cron jobs"
fi

echo "Cleanup finished. Backups are kept in /var/backups/confman/."
