# Helpers shared by the test scripts (sourced, not executed).

PASS=0
FAIL=0
SKIP=0

section() { printf '\n--- %s ---\n' "$*"; }
pass()    { echo "  [PASS] $*"; PASS=$((PASS + 1)); }
fail()    { echo "  [FAIL] $*"; FAIL=$((FAIL + 1)); }
skip()    { echo "  [SKIP] $*"; SKIP=$((SKIP + 1)); }

# check <description> <expected> <actual>
check() {
    if [ "$3" = "$2" ]; then
        pass "($3) $1"
    else
        fail "$1 (expected $2, got $3)"
    fi
}

# expect_ok <description> <command...>: the command must succeed
expect_ok() {
    local desc=$1; shift
    if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

# expect_fail <description> <command...>: the command must fail
expect_fail() {
    local desc=$1; shift
    if "$@" >/dev/null 2>&1; then fail "$desc"; else pass "$desc"; fi
}

summary() {
    echo
    echo "=========================================================="
    printf '   %s: %d PASSED, %d FAILED, %d SKIPPED\n' "$1" "$PASS" "$FAIL" "$SKIP"
    echo "=========================================================="
    [ "$FAIL" -eq 0 ]
}
