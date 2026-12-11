#!/usr/bin/env bash
# Runs the whole test-suite: API end-to-end tests, then infrastructure tests.
# Invoked by `make run-tests`.
cd "$(dirname "$0")/.."

status=0
tests/api-tests.sh || status=1
tests/infra-tests.sh || status=1

# The API tests end with a burst of sign-ups that triggers the rate limit.
# Wait until the window has expired so the system is left as it was.
BURST_FILE="${TMPDIR:-/tmp}/pokeapi-signup-burst"
if [ -f "$BURST_FILE" ]; then
    remaining=$(( $(cat "$BURST_FILE") + 61 - $(date +%s) ))
    rm -f "$BURST_FILE"
    if [ "$remaining" -gt 0 ]; then
        echo
        echo "Waiting ${remaining}s for the sign-up rate-limit window to expire..."
        sleep "$remaining"
    fi
fi

echo
if [ $status -eq 0 ]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; fi
exit $status
