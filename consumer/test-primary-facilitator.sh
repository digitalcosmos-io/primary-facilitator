#!/usr/bin/env bash
# The assertion suite of primary-facilitator.sh. Copy it next to the helper: it needs nothing
# but bash, git and the helper, and stands in for the cluster with a stub command it writes
# itself. Run it after copying, and again whenever you update the helper.
#
#   test-primary-facilitator.sh [path/to/primary-facilitator.sh]
set -uo pipefail

HELPER=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/primary-facilitator.sh}
[ -f "$HELPER" ] || { echo "no helper at $HELPER" >&2; exit 2; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
BIN=$T/bin OUT=$T/out RAN=$T/local-ran TREE=$T/tree
mkdir -p "$BIN"
SYS=/usr/bin:/bin
passed=0 failed=0

ok() { passed=$((passed + 1)); printf 'ok %d - %s\n' "$((passed + failed))" "$1"; }
bad() { failed=$((failed + 1)); printf 'not ok %d - %s\n' "$((passed + failed))" "$1"; sed 's/^/    /' "$OUT"; }
# expect RC PATTERN DESCRIPTION — judge the last run (exit code in $rc, output in $OUT).
expect() {
  if [ "$rc" = "$1" ] && grep -q -- "$2" "$OUT"; then ok "$3"; else echo "    (exit $rc, wanted $1 and '$2')" >>"$OUT"; bad "$3"; fi
}
# stub CONTRACT USABLE REASON SUBMIT_EXIT WAIT_EXIT [WAIT_SECONDS] — a primary-facilitator that answers as told.
stub() {
  cat >"$BIN/primary-facilitator" <<STUB
#!/bin/sh
case "\$1" in
  discover) printf '%s\n%s\n%s\n' '$1' '$2' '$3'; [ '$2' = true ] || exit 94 ;;
  run) [ '$4' = 0 ] || exit $4; echo unit-abc1234-0f0f0f ;;
  wait) sleep ${6:-0}; echo "stub followed run \$2 on the cluster"; exit $5 ;;
esac
STUB
  chmod 755 "$BIN/primary-facilitator"
}
# verify [MODE] — run the helper for stage "unit" in $TREE; the local command leaves a mark.
verify() {
  rm -f "$RAN"
  (cd "$TREE" && env PATH="$PATHS" PRIMARY_FACILITATOR_MODE="${1:-auto}" bash "$HELPER" run unit -- \
    sh -c "echo local-run; touch '$RAN'; exit ${LOCAL_EXIT:-0}") >"$OUT" 2>&1
  rc=$?
}
ran_locally() { [ -e "$RAN" ]; }

git init -q "$TREE" 2>/dev/null
git -C "$TREE" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m one

PATHS=$SYS
verify; expect 0 'running locally (no primary-facilitator command on PATH)' 'without an installation the stage runs locally and says why'
ran_locally || { : >"$OUT"; bad 'the local command ran'; }
PATHS=$BIN:$SYS
stub 1 false 'the cluster does not answer' 0 0
verify; expect 0 'running locally (the cluster does not answer)' 'an installation that is not usable gives a local run with its reason'
stub 2 true '' 0 0
verify; expect 0 'speaks contract 2, this helper speaks 1' 'an installation speaking another contract is not used'
ran_locally && ok 'and the stage ran locally instead' || { : >"$OUT"; bad 'and the stage ran locally instead'; }
stub 1 true '' 0 0
verify; expect 0 'run unit-abc1234-0f0f0f on the cluster' 'a usable installation runs the stage on the cluster and names the run first'
ran_locally && { : >"$OUT"; bad 'a stage that ran on the cluster is not run locally as well'; } || ok 'a stage that ran on the cluster is not run locally as well'
stub 1 true '' 0 7
verify; expect 7 'on the cluster' "a failing stage fails with the stage's own exit code"
ran_locally && { : >"$OUT"; bad 'a red test is never re-run locally'; } || ok 'a red test is never re-run locally'
stub 1 true '' 0 2
verify; expect 2 'on the cluster' 'a stage that exits 2 is the stage refusing, not the helper'
stub 1 true '' 0 90
verify; expect 0 'not the stage — running locally instead' 'a cluster failure while the run executes falls back to a local run'
stub 1 true '' 96 0
verify; expect 0 'the cluster failed (exit 96)' 'a cluster failure at submission falls back to a local run'
stub 1 true '' 0 90
LOCAL_EXIT=5 verify; expect 5 'local-run' "the fallback's verdict is the local command's"
verify cluster; expect 90 'not a verdict on the code' 'cluster mode returns the cluster failure and runs nothing locally'
stub 1 false 'no test node is ready' 0 0
verify cluster; expect 94 'not run — no test node is ready' 'cluster mode exits 94 when nothing is usable'
ran_locally && { : >"$OUT"; bad 'cluster mode never runs locally'; } || ok 'cluster mode never runs locally'
stub 1 true '' 0 0
verify local; expect 0 'local-run' 'local mode runs locally'
grep -q 'stub followed' "$OUT" && bad 'local mode never asks the installation' || ok 'local mode never asks the installation'
verify sometimes; expect 95 'must be auto, local or cluster' 'an unknown mode is a usage error, exit 95'

# The cluster tests a commit; the local command tests the tree.
echo change >"$TREE/uncommitted-file"
verify; expect 0 'running locally (uncommitted changes' 'with uncommitted changes auto mode runs locally and says why'
ran_locally && ok 'and it really ran locally' || { : >"$OUT"; bad 'and it really ran locally'; }
verify cluster; expect 94 'not run — uncommitted changes' 'with uncommitted changes cluster mode refuses, exit 94'
rm "$TREE/uncommitted-file"

# A linked worktree is a tree like any other.
git -C "$TREE" worktree add -q "$T/linked" -b work/x 2>/dev/null
MAIN=$TREE TREE=$T/linked
verify; expect 0 'run unit-abc1234-0f0f0f on the cluster' 'a clean linked worktree runs on the cluster'
echo change >"$TREE/uncommitted-file"
verify; expect 0 'running locally (uncommitted changes' 'a linked worktree with uncommitted changes runs locally'
rm "$TREE/uncommitted-file"
TREE=$MAIN

# Stopped while the run executes: the run continues, and the helper says how to reach it.
stub 1 true '' 0 0 30
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" run unit -- true) >"$OUT" 2>&1 &
helper=$!
i=0; until grep -q 'on the cluster' "$OUT" 2>/dev/null || [ "$i" -ge 50 ]; do i=$((i + 1)); sleep 0.1; done
kill -TERM "$helper" 2>/dev/null
pkill -TERM -P "$helper" 2>/dev/null
wait "$helper" 2>/dev/null; rc=$?
expect 130 'interrupted — run unit-abc1234-0f0f0f continues on the cluster: primary-facilitator wait' 'a stopped helper says the run continues and how to reach it'

# What it is, and where a stage would run.
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" version) >"$OUT" 2>&1; rc=$?
expect 0 '^primary-facilitator.sh [0-9][0-9.]* (contract 1)$' 'version names the helper and its contract'
stub 1 true '' 0 0
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
expect 0 '^cluster$' 'status names the cluster when it would be used'
(cd "$TREE" && env PATH="$SYS" bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
expect 0 '^local (no primary-facilitator command on PATH)$' 'status names the reason when it would not'
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" run unit) >"$OUT" 2>&1; rc=$?
expect 95 'usage:' 'a call without a local command is a usage error, exit 95'

if [ "$failed" = 0 ]; then printf 'all %d checks passed\n' "$passed"; else printf '%d of %d checks FAILED\n' "$failed" "$((passed + failed))"; exit 1; fi
