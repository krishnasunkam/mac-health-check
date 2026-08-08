#!/usr/bin/env bash
# Plain bash test runner for scripts/health.sh, no framework, bash 3.2 compatible.
# Sources the script with MHC_LIB=1, which defines the pure functions and
# returns before any system measurement runs. Every assertion prints one
# line; the script exits 0 only when every assertion passed.

# Locate this script's own directory so the suite runs from anywhere.
SELF="$0"
SCRIPT_DIR=$(cd "$(dirname "$SELF")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
HEALTH_SH="$REPO_ROOT/scripts/health.sh"

PASS=0
FAIL=0

# assert_eq DESCRIPTION ACTUAL EXPECTED
assert_eq() {
  local desc="$1" actual="$2" expected="$3"
  if [ "$actual" = "$expected" ]; then
    printf 'ok   - %s\n' "$desc"
    PASS=$((PASS + 1))
  else
    printf 'FAIL - %s (expected [%s], got [%s])\n' "$desc" "$expected" "$actual"
    FAIL=$((FAIL + 1))
  fi
}

# assert_true DESCRIPTION -- runs the rest of the args as a command, passes
# if it returns 0.
assert_true() {
  local desc="$1"
  shift
  if "$@"; then
    printf 'ok   - %s\n' "$desc"
    PASS=$((PASS + 1))
  else
    printf 'FAIL - %s (expected success/true, got failure)\n' "$desc"
    FAIL=$((FAIL + 1))
  fi
}

# assert_false DESCRIPTION -- passes if the command returns nonzero.
assert_false() {
  local desc="$1"
  shift
  if "$@"; then
    printf 'FAIL - %s (expected failure/false, got success)\n' "$desc"
    FAIL=$((FAIL + 1))
  else
    printf 'ok   - %s\n' "$desc"
    PASS=$((PASS + 1))
  fi
}

# ---- load the seam: pure functions only, no system measurement ----
MHC_LIB=1 . "$HEALTH_SH"

echo "== grade_lo boundaries (higher is worse; amber=80 red=90) =="
assert_eq "grade_lo 79 (below amber)"        "$(grade_lo 79 80 90)" "0"
assert_eq "grade_lo 80 (amber boundary, inclusive)" "$(grade_lo 80 80 90)" "1"
assert_eq "grade_lo 89 (still amber)"        "$(grade_lo 89 80 90)" "1"
assert_eq "grade_lo 90 (red boundary)"       "$(grade_lo 90 80 90)" "2"
assert_eq "grade_lo 95 (well into red)"      "$(grade_lo 95 80 90)" "2"

echo "== grade_hi boundaries (lower is worse; amber=40 red=20) =="
assert_eq "grade_hi 41 (above amber)"        "$(grade_hi 41 40 20)" "0"
assert_eq "grade_hi 40 (amber boundary, inclusive)" "$(grade_hi 40 40 20)" "1"
assert_eq "grade_hi 21 (still amber)"        "$(grade_hi 21 40 20)" "1"
assert_eq "grade_hi 20 (red boundary)"       "$(grade_hi 20 40 20)" "2"
assert_eq "grade_hi 10 (well into red)"      "$(grade_hi 10 40 20)" "2"

echo "== is_exempt: TRUE for Apple maintenance daemons and kernel_task =="
for name in kernel_task WindowServer launchd logd configd \
            photolibraryd photoanalysisd mediaanalysisd backupd cloudd bird \
            mds mds_stores mdworker mdworker_shared mdsync Spotlight; do
  assert_true "is_exempt $name" is_exempt "$name"
done

echo "== is_exempt: FALSE for ordinary processes (the allowlist blind spot) =="
assert_false 'is_exempt "Google Chrome Helper (Renderer)"' is_exempt "Google Chrome Helper (Renderer)"
assert_false "is_exempt Python"  is_exempt "Python"
assert_false "is_exempt node"    is_exempt "node"
assert_false "is_exempt claude"  is_exempt "claude"
assert_false "is_exempt bash"    is_exempt "bash"
assert_false "is_exempt ffmpeg"  is_exempt "ffmpeg"
assert_false "is_exempt Xcode"   is_exempt "Xcode"

echo "== ps_seconds: format conversions =="
assert_eq 'ps_seconds "45" (SS)'                "$(ps_seconds "45")"          "45"
assert_eq 'ps_seconds "12:40.57" (MM:SS.CC)'    "$(ps_seconds "12:40.57")"    "760.57"
assert_eq 'ps_seconds "09:42:15" (HH:MM:SS)'    "$(ps_seconds "09:42:15")"    "34935"
assert_eq 'ps_seconds "02-03:04:05" (DD-HH:MM:SS)' "$(ps_seconds "02-03:04:05")" "183845"
assert_eq 'ps_seconds "00:00" (zero)'           "$(ps_seconds "00:00")"       "0"

echo "== bump: raises WORST to the higher value, never lowers it =="
WORST=0
bump 1
assert_eq "bump 1 from 0 raises WORST" "$WORST" "1"
bump 0
assert_eq "bump 0 leaves WORST at 1 (never lowers)" "$WORST" "1"
bump 2
assert_eq "bump 2 raises WORST to 2" "$WORST" "2"

echo "== threshold overrides reach the graders (SWAP_RED=8192) =="
# Source fresh in a subshell with the override exported BEFORE sourcing, so
# the script's own default-assignment (SWAP_RED, defaulting to 4096) picks
# it up. This exercises the real path a caller uses to retune a threshold,
# not just a hand-fed literal passed straight to the grader.
OVERRIDE_RESULT=$(
  export SWAP_RED=8192
  MHC_LIB=1 . "$HEALTH_SH"
  grade_lo 5000 "$SWAP_AMBER" "$SWAP_RED"
)
assert_eq "swap 5000 grades amber (1) once SWAP_RED=8192, not red (2)" "$OVERRIDE_RESULT" "1"

# ---- summary ----
echo "------------------------------------------------------------"
printf 'passed: %d  failed: %d\n' "$PASS" "$FAIL"

if [ "$FAIL" -eq 0 ]; then
  exit 0
else
  exit 1
fi
