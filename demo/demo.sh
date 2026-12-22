#!/usr/bin/env bash
# demo/demo.sh: a guided live demo of confman for the presentation.
# Press Enter to move to each step (13 steps). Uses configs/config.yaml.
# Usage: sudo bash demo/demo.sh        (undo afterwards: sudo bash demo/cleanup.sh)

set -u
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR" || exit 1
CFG=configs/config.yaml

if [[ "$(id -u)" -ne 0 ]]; then
    echo "Run as root: sudo bash demo/demo.sh"
    exit 3
fi

B=$'\e[1m' Y=$'\e[33m' R=$'\e[0m'
step() {
    echo
    printf '%s============================================================%s\n' "$B" "$R"
    printf '%s STEP %s%s\n' "$B" "$1" "$R"
    printf '%s============================================================%s\n' "$B" "$R"
    read -r -p "(press Enter) " _
}
run() {
    printf '%s$ %s%s\n' "$Y" "$*" "$R"
    "$@"
    printf '%s(exit code %s)%s\n' "$Y" "$?" "$R"
}

step "1: The desired state, written in config.yaml"
run cat "$CFG"

step "2: Validate the config, then a broken one"
run ./confman.sh validate "$CFG"
run ./confman.sh validate configs/broken.yaml

step "3: Dry run: what would change?"
run ./confman.sh apply "$CFG" --dry-run

step "4: Apply the configuration"
run ./confman.sh apply "$CFG"

step "5: Apply again: nothing changes (idempotent)"
run ./confman.sh apply "$CFG"

step "6: Check for drift: the system matches"
run ./confman.sh check "$CFG"

step "7: Somebody changes the system by hand"
run bash demo/break_things.sh

step "8: Check for drift: confman finds every change"
run ./confman.sh check "$CFG"

step "9: Apply fixes the drift"
run ./confman.sh apply "$CFG"

step "10: Check again: clean"
run ./confman.sh check "$CFG"

step "11: Reports for people and for programs (HTML and JSON)"
bash demo/break_things.sh >/dev/null 2>&1
run ./confman.sh check "$CFG" --format html --output /tmp/confman-report.html
echo "Open /tmp/confman-report.html in a browser to see the report page."
if command -v python3 >/dev/null 2>&1; then
    printf '%s$ ./confman.sh check %s --format json --output - | python3 -m json.tool | head -20%s\n' "$Y" "$CFG" "$R"
    ./confman.sh check "$CFG" --format json --output - | python3 -m json.tool | head -20
fi
run ./confman.sh apply "$CFG" --quiet

step "12: Scheduled drift checks with cron"
run ./confman.sh schedule "$CFG" --every 15
run cat /etc/cron.d/confman-config
run ./confman.sh unschedule "$CFG"

step "13: Removing things the same way: state: absent"
run cat configs/remove_demo.yaml
run ./confman.sh apply configs/remove_demo.yaml --dry-run

echo
echo "Demo finished. Logs: logs/confman.log  Reports: logs/drift_*"
echo "Undo the demo with: sudo bash demo/cleanup.sh"
