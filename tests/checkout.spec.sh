#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECKOUT_HOOK="${REPO_ROOT}/hooks/checkout"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
mkdir -p "$HOME"
cat >"$HOME/.gitconfig" <<'CFG'
[user]
  name = Test User
  email = test@example.com
[init]
  defaultBranch = main
CFG

ORIGIN="$TMP/origin.git"
SEED="$TMP/seed"
git init -q --bare "$ORIGIN"
git -C "$ORIGIN" config uploadpack.allowAnySHA1InWant true
git clone -q "file://$ORIGIN" "$SEED"

commit_file() {
  local dir="$1" file="$2" content="$3" msg="$4"
  printf '%s\n' "$content" >"${dir}/${file}"
  git -C "$dir" add "$file"
  git -C "$dir" commit -q -m "$msg"
}

commit_file "$SEED" a.txt "v1" "c1"
C1="$(git -C "$SEED" rev-parse HEAD)"
commit_file "$SEED" b.txt "v2" "c2"
C2="$(git -C "$SEED" rev-parse HEAD)"
commit_file "$SEED" c.txt "v3" "c3"
C3="$(git -C "$SEED" rev-parse HEAD)"
git -C "$SEED" push -q origin main

# Create a PR branch with a commit
git -C "$SEED" checkout -q -b feat-pr
commit_file "$SEED" pr.txt "pr-change" "pr commit"
CPR="$(git -C "$SEED" rev-parse HEAD)"
git -C "$SEED" push -q origin feat-pr

# Create an orphan/other-branch commit NOT on main
git -C "$SEED" checkout -q --orphan rogue
git -C "$SEED" rm -rfq .
commit_file "$SEED" rogue.txt "bad" "rogue commit"
CROGUE="$(git -C "$SEED" rev-parse HEAD)"
git -C "$SEED" push -q origin rogue

pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

# 1. Cold PR direct shallow checkout (does not create mirror)
MIRRORS="$TMP/mirrors-empty"
mkdir -p "$MIRRORS"
W1="$TMP/w1"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$CPR" \
BUILDKITE_BRANCH="feat-pr" \
BUILDKITE_PULL_REQUEST="42" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W1" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
BUILDKITE_PLUGIN_SHALLOW_CLONE_DEPTH="1" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W1" rev-parse HEAD)" == "$CPR" ]] || fail "t1 HEAD mismatch"
[[ "$(git -C "$W1" rev-parse --is-shallow-repository)" == "true" ]] || fail "t1 not shallow"
[[ -z "$(ls -A "$MIRRORS")" ]] || fail "t1 unexpectedly created mirror"
pass "cold PR direct shallow checkout (no mirror created)"

# 2. Non-PR branch checkout at tip with commit verification
W2="$TMP/w2"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$C3" \
BUILDKITE_BRANCH="main" \
BUILDKITE_PULL_REQUEST="false" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W2" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W2" rev-parse HEAD)" == "$C3" ]] || fail "t2 HEAD mismatch"
pass "non-PR branch tip checkout passes commit verification"

# 3. Non-PR branch checkout behind tip (deepens to verify ancestor)
W3="$TMP/w3"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$C1" \
BUILDKITE_BRANCH="main" \
BUILDKITE_PULL_REQUEST="false" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W3" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W3" rev-parse HEAD)" == "$C1" ]] || fail "t3 HEAD mismatch"
pass "non-PR behind-tip checkout deepens and passes commit verification"

# 4. Non-PR spoofed commit NOT on branch fails fast
W4="$TMP/w4"
if BUILDKITE_REPO="file://$ORIGIN" \
  BUILDKITE_COMMIT="$CROGUE" \
  BUILDKITE_BRANCH="main" \
  BUILDKITE_PULL_REQUEST="false" \
  BUILDKITE_BUILD_CHECKOUT_PATH="$W4" \
  BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  BUILDKITE_CHECKOUT_ATTEMPTS="3" \
  bash "$CHECKOUT_HOOK" >/dev/null 2>&1; then
  fail "t4 should have rejected commit not on main"
fi
pass "non-PR commit not on branch rejected by commit verification"

# 5. BUILDKITE_GIT_COMMIT_VERIFICATION=off allows skipping verification
W5="$TMP/w5"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$CROGUE" \
BUILDKITE_BRANCH="main" \
BUILDKITE_PULL_REQUEST="false" \
BUILDKITE_GIT_COMMIT_VERIFICATION="off" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W5" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W5" rev-parse HEAD)" == "$CROGUE" ]] || fail "t5 HEAD mismatch"
pass "BUILDKITE_GIT_COMMIT_VERIFICATION=off respected"

# 6. BUILDKITE_COMMIT=HEAD resolves branch tip
W6="$TMP/w6"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="HEAD" \
BUILDKITE_BRANCH="main" \
BUILDKITE_PULL_REQUEST="false" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W6" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W6" rev-parse HEAD)" == "$C3" ]] || fail "t6 HEAD mismatch"
pass "BUILDKITE_COMMIT=HEAD resolves branch tip"

# 7. Warm mirror read-only reuse
MIRRORS_WARM="$TMP/mirrors-warm"
mkdir -p "$MIRRORS_WARM"
SLUG="$(printf '%s' "file://$ORIGIN" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
git clone -q --mirror "file://$ORIGIN" "${MIRRORS_WARM}/${SLUG}"
W7="$TMP/w7"
OUT7="$(BUILDKITE_REPO="file://$ORIGIN" \
  BUILDKITE_COMMIT="$C3" \
  BUILDKITE_BRANCH="main" \
  BUILDKITE_PULL_REQUEST="false" \
  BUILDKITE_BUILD_CHECKOUT_PATH="$W7" \
  BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS_WARM" \
  bash "$CHECKOUT_HOOK" 2>&1)"
[[ "$OUT7" == *"Reusing existing mirror read-only"* ]] || fail "t7 did not reuse warm mirror"
[[ "$(git -C "$W7" rev-parse HEAD)" == "$C3" ]] || fail "t7 HEAD mismatch"
pass "warm mirror reused read-only"

# 8. Half-cloned / corrupt mirror falls back cleanly to cold direct shallow checkout
MIRRORS_CORRUPT="$TMP/mirrors-corrupt"
mkdir -p "${MIRRORS_CORRUPT}/${SLUG}"
W8="$TMP/w8"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$CPR" \
BUILDKITE_BRANCH="feat-pr" \
BUILDKITE_PULL_REQUEST="42" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W8" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS_CORRUPT" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W8" rev-parse HEAD)" == "$CPR" ]] || fail "t8 HEAD mismatch"
pass "corrupt/in-progress mirror falls back cleanly to direct shallow clone"

# 9. Non-clean checkout dir reuse cleans untracked files and switches commit
printf 'dirty\n' >"${W8}/untracked.tmp"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$C2" \
BUILDKITE_BRANCH="main" \
BUILDKITE_PULL_REQUEST="false" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W8" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ ! -e "${W8}/untracked.tmp" ]] || fail "t9 did not clean untracked file"
[[ "$(git -C "$W8" rev-parse HEAD)" == "$C2" ]] || fail "t9 HEAD mismatch"
pass "non-clean checkout dir cleaned and updated"

# 10. Non-existent commit on a PR build fails non-zero (errexit preserved in retry loop)
W10="$TMP/w10"
if BUILDKITE_REPO="file://$ORIGIN" \
  BUILDKITE_COMMIT="deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" \
  BUILDKITE_BRANCH="feat-pr" \
  BUILDKITE_PULL_REQUEST="42" \
  BUILDKITE_BUILD_CHECKOUT_PATH="$W10" \
  BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  BUILDKITE_CHECKOUT_ATTEMPTS="1" \
  bash "$CHECKOUT_HOOK" >/dev/null 2>&1; then
  fail "t10 should have failed for non-existent PR commit"
fi
pass "failed PR checkout exits non-zero instead of succeeding"

# 11. PR build with BUILDKITE_COMMIT=HEAD fetches refs/pull/<pr>/head, not branch tip
git -C "$SEED" checkout -q feat-pr
commit_file "$SEED" pr-merge.txt "merge-ref" "pr ref commit"
CPR_REF="$(git -C "$SEED" rev-parse HEAD)"
git -C "$SEED" push -q origin "HEAD:refs/pull/42/head"
W11="$TMP/w11"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="HEAD" \
BUILDKITE_BRANCH="feat-pr" \
BUILDKITE_PULL_REQUEST="42" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W11" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W11" rev-parse HEAD)" == "$CPR_REF" ]] || fail "t11 expected PR ref commit $CPR_REF, got $(git -C "$W11" rev-parse HEAD)"
pass "PR build with BUILDKITE_COMMIT=HEAD checks out refs/pull/<pr>/head"

# 12. Pinned tag build (GitHub sets BUILDKITE_BRANCH=tag) skips branch verification
git -C "$SEED" tag v1.0.0 "$C2"
git -C "$SEED" push -q origin refs/tags/v1.0.0
W12="$TMP/w12"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$C2" \
BUILDKITE_BRANCH="v1.0.0" \
BUILDKITE_TAG="v1.0.0" \
BUILDKITE_PULL_REQUEST="false" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W12" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W12" rev-parse HEAD)" == "$C2" ]] || fail "t12 HEAD mismatch"
pass "tag build skips branch commit verification"

# 13. Custom BUILDKITE_REFSPEC build skips branch verification
W13="$TMP/w13"
BUILDKITE_REPO="file://$ORIGIN" \
BUILDKITE_COMMIT="$CROGUE" \
BUILDKITE_BRANCH="main" \
BUILDKITE_REFSPEC="refs/heads/rogue" \
BUILDKITE_PULL_REQUEST="false" \
BUILDKITE_BUILD_CHECKOUT_PATH="$W13" \
BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  bash "$CHECKOUT_HOOK"
[[ "$(git -C "$W13" rev-parse HEAD)" == "$CROGUE" ]] || fail "t13 HEAD mismatch"
pass "custom BUILDKITE_REFSPEC build skips branch commit verification"

# 14. Missing custom BUILDKITE_REFSPEC fails even when pinned SHA exists in reused checkout
if BUILDKITE_REPO="file://$ORIGIN" \
  BUILDKITE_COMMIT="$CROGUE" \
  BUILDKITE_BRANCH="main" \
  BUILDKITE_REFSPEC="refs/heads/does-not-exist" \
  BUILDKITE_PULL_REQUEST="false" \
  BUILDKITE_BUILD_CHECKOUT_PATH="$W13" \
  BUILDKITE_GIT_MIRRORS_PATH="$MIRRORS" \
  BUILDKITE_CHECKOUT_ATTEMPTS="1" \
  bash "$CHECKOUT_HOOK" >/dev/null 2>&1; then
  fail "t14 should have failed when BUILDKITE_REFSPEC fetch fails on reused checkout"
fi
pass "failed BUILDKITE_REFSPEC fetch is not masked by cached local commit"

printf '\nAll 14 tests passed.\n'
