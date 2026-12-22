#!/usr/bin/env bash
# demo/break_things.sh: create configuration drift on purpose, for the demo.
# Run after 'sudo ./confman.sh apply configs/config.yaml'.
# Usage: sudo bash demo/break_things.sh

if [[ "$(id -u)" -ne 0 ]]; then
    echo "Run as root: sudo bash demo/break_things.sh"
    exit 3
fi

echo "Making manual changes:"

usermod -s /bin/sh alice && echo "  - alice's shell changed to /bin/sh"

gpasswd -d alice developers >/dev/null 2>&1 && echo "  - alice removed from group developers"

sed -i 's/^APP_ENV=.*/APP_ENV="staging"/' /etc/environment && echo "  - APP_ENV changed to staging in /etc/environment"

echo "Hacked by someone" > /etc/motd && echo "  - /etc/motd overwritten"

chmod 666 /etc/confman-demo/app.conf && echo "  - /etc/confman-demo/app.conf made world-writable (666)"

if DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq tree >/dev/null 2>&1; then
    echo "  - package tree removed"
fi
