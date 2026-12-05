#!/usr/bin/env bash
# Checks that the e2e scripts' seeds still run (#4183): each script runs with
# E2E_SEED_ONLY=1 (tools/e2e/lib.sh), so its database, seeds, server and
# sign-in link run as usual, and it stops, passing, at its first browser
# step. A seed that crashes (a write the policy refuses, a renamed function)
# fails its script here, without Chromium or playwright.
#
#   tools/e2e/check-seeds.sh                       # every script
#   tools/e2e/check-seeds.sh list-chrome visualise # just these
#
# Prints one line per script and the log of each that failed; exits 1 if any
# did. Scripts run one at a time, each on its own database; two runs at once
# need a PORT each.
set -uo pipefail
cd "$(dirname "$0")/../.."

if [[ $# -gt 0 ]]; then
  scripts=()
  for name in "$@"; do scripts+=("tools/e2e/$(basename "${name%.sh}").sh"); done
else
  # Every script that sets up through lib.sh; lib.sh and this one aside.
  mapfile -t scripts < <(grep -lF 'source "$(dirname "$0")/lib.sh"' tools/e2e/*.sh |
    grep -vxF tools/e2e/check-seeds.sh)
fi

failed=()
for script in "${scripts[@]}"; do
  if [[ ! -f "$script" ]]; then
    echo "missing  $script"
    failed+=("$script")
    continue
  fi
  log="$(mktemp)"
  if E2E_SEED_ONLY=1 bash "$script" > "$log" 2>&1; then
    echo "ok       $script"
    rm -f "$log"
  else
    echo "FAILED   $script (log: $log)"
    tail -20 "$log" | sed 's/^/    /'
    failed+=("$script")
  fi
done

if [[ ${#failed[@]} -gt 0 ]]; then
  echo "${#failed[@]} of ${#scripts[@]} seeds failed: ${failed[*]}"
  exit 1
fi
echo "all ${#scripts[@]} seeds ran"
