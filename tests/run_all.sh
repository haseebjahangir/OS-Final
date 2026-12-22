#!/usr/bin/env bash
# tests/run_all.sh: run every unit test file and print a grand total.
# The unit tests need no root and change nothing on the system.
# Usage: bash tests/run_all.sh

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

TESTS=(test_parser.sh test_users.sh test_env.sh test_packages.sh test_files.sh
       test_services.sh test_drift.sh test_cli.sh)
failed=()
total_pass=0 total_fail=0 total_skip=0
out=$(mktemp)
trap 'rm -f "$out"' EXIT

for t in "${TESTS[@]}"; do
    echo "################ $t"
    bash "$t" 2>&1 | tee "$out"
    rc=${PIPESTATUS[0]}
    [[ "$rc" -eq 0 ]] || failed+=("$t")
    line=$(grep -E '^Passed: ' "$out" | tail -n1)
    if [[ "$line" =~ Passed:\ ([0-9]+)\ +Failed:\ ([0-9]+)(\ +Skipped:\ ([0-9]+))? ]]; then
        total_pass=$((total_pass + BASH_REMATCH[1]))
        total_fail=$((total_fail + BASH_REMATCH[2]))
        total_skip=$((total_skip + ${BASH_REMATCH[4]:-0}))
    fi
    echo
done

echo "================================================"
printf '%-16s %s\n' "Test files:" "${#TESTS[@]}"
printf '%-16s %s\n' "Tests passed:" "$total_pass"
printf '%-16s %s\n' "Tests failed:" "$total_fail"
printf '%-16s %s\n' "Tests skipped:" "$total_skip"
echo "================================================"
if [[ ${#failed[@]} -eq 0 ]]; then
    echo "ALL TEST FILES PASSED"
else
    echo "FAILED: ${failed[*]}"
    exit 1
fi
