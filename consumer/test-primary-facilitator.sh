#!/usr/bin/env bash
# The assertion suite of primary-facilitator.sh. Copy it next to the helper: it needs nothing
# but bash, git and the helper, and stands in for the cluster with a stub command it writes
# itself. Run it after copying, and again whenever you update the helper.
#
#   test-primary-facilitator.sh [path/to/primary-facilitator.sh]
set -uo pipefail
# The caller's session must not decide the checks: each sets what it needs.
unset PRIMARY_FACILITATOR_MODE PRIMARY_FACILITATOR_OFFLOAD PRIMARY_FACILITATOR_BUSY_LOAD PRIMARY_FACILITATOR_PRIORITY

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
  discover)
    echo discover >>"$BIN/discovers"
    # The kit the installation ships is the fourth field (STUB_KIT; none: an older installation).
    printf '%s\n%s\n%s\n%s\n' '$1' '$2' '$3' "\${STUB_KIT:-}"; [ '$2' = true ] || exit 94 ;;
  run) [ '$4' = 0 ] || exit $4; echo unit-abc1234-0f0f0f ;;
  wait) sleep ${6:-0}; echo "stub followed run \$2 on the cluster"; exit $5 ;;
  policy) cat "$BIN/machine-level" 2>/dev/null; exit 0 ;;
  pipeline) echo "stub pipeline \$2 on the cluster"; exit \${STUB_PIPELINE_EXIT:-0} ;;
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
cat >"$BIN/primary-facilitator" <<'STUB'
#!/bin/sh
echo 'primary-facilitator: the primary at runner-01 cannot be reached' >&2; exit 94
STUB
verify; expect 0 'running locally (the primary at runner-01 cannot be reached)' 'a discover that answers only on stderr gives its own reason, not a contract mismatch'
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
stub 1 true '' 0 97
verify; expect 97 'was stopped by the session that started it' 'a run stopped on purpose is returned as 97'
ran_locally && { : >"$OUT"; bad 'and nothing runs locally in its place'; } || ok 'and nothing runs locally in its place'
stub 1 true '' 0 90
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

# How much goes to the cluster: a level, set on the call, for the session or in the manifest.
# offload [helper options…] — like verify, for stage "unit", with ENVS in the environment.
offload() {
  rm -f "$RAN"
  # shellcheck disable=SC2086
  (cd "$TREE" && env PATH="$PATHS" ${ENVS:-} bash "$HELPER" run "$@" unit -- sh -c "echo local-run; touch '$RAN'") >"$OUT" 2>&1
  rc=$?
}
manifest() { mkdir -p "$TREE/.primary-facilitator"; printf '%s\n' "$@" >"$TREE/.primary-facilitator/project.conf"; git -C "$TREE" add -A; git -C "$TREE" -c user.name=t -c user.email=t@example.invalid commit -q -m manifest; }
on_cluster() { if [ "$rc" = 0 ] && grep -q 'run unit-abc1234-0f0f0f on the cluster' "$OUT" && ! ran_locally; then ok "$1"; else bad "$1"; fi; }
stub 1 true '' 0 0
offload --offload off; expect 0 'local-run' 'offload off runs locally'
grep -q 'stub followed' "$OUT" && bad 'offload off never asks the installation' || ok 'offload off never asks the installation'
offload --offload landing; expect 0 'running locally (offload is landing (--offload landing) and this is not a landing run)' 'level landing keeps an ordinary run local and says why'
offload --offload landing --priority land; on_cluster 'level landing sends a landing run to the cluster'
ENVS=PRIMARY_FACILITATOR_PRIORITY=land offload --offload landing; on_cluster 'the priority can come from the environment'
offload --offload heavy; expect 0 'the stage is not marked heavy' 'level heavy keeps an unmarked stage local'
manifest 'stage.unit.offload = heavy'
offload --offload heavy; on_cluster 'level heavy sends a stage marked heavy'
offload --offload landing; expect 0 'not a landing run' 'a heavy stage stays local at level landing'
manifest 'stage.unit.offload = always'
offload --offload landing; on_cluster 'a stage marked always goes at every level'
offload --offload off; expect 0 'local-run' 'but not at level off'
manifest 'offload = heavy'
ENVS=PRIMARY_FACILITATOR_BUSY_LOAD=0 offload --offload busy; on_cluster 'level busy sends an unmarked stage while this machine is loaded'
ENVS=PRIMARY_FACILITATOR_BUSY_LOAD=100000 offload --offload busy; expect 0 'this machine is not loaded' 'and keeps it local while it is not'
offload; expect 0 'offload is heavy (offload = heavy in the manifest)' 'the manifest sets the level when nothing else does'
ENVS=PRIMARY_FACILITATOR_OFFLOAD=all offload; on_cluster 'the environment overrules the manifest'
ENVS=PRIMARY_FACILITATOR_OFFLOAD=all offload --offload off; expect 0 'local-run' 'the call overrules the environment'
ENVS=PRIMARY_FACILITATOR_MODE=auto offload; on_cluster 'the earlier switch still works and overrules the manifest'
# A level a person set for this machine, asked of the installed command: after the session's,
# before the manifest's.
echo landing >"$BIN/machine-level"
offload; expect 0 "offload is landing (this machine's setting: primary-facilitator policy set offload landing)" 'a level set for this machine overrules the manifest'
ENVS=PRIMARY_FACILITATOR_OFFLOAD=all offload; on_cluster 'and the session overrules the machine'
rm "$BIN/machine-level"
offload; expect 0 'offload is heavy (offload = heavy in the manifest)' 'without one the manifest decides again'
manifest 'offload = all' 'stage.unit.offload = never'
offload; expect 0 'running locally (stage.unit.offload = never)' 'a stage marked never stays local at level all'
ENVS=PRIMARY_FACILITATOR_OFFLOAD=only offload; expect 0 'stage.unit.offload = never' 'and when the session asks for only'
offload --offload all; on_cluster 'the call overrules never'
offload --offload heavy; expect 0 'stage.unit.offload = never' 'a call below all does not'
manifest 'offload = only'
stub 1 false 'no test node is ready' 0 0
offload; expect 94 'not run — no test node is ready' 'level only from the manifest never runs locally'
offload --offload all; expect 0 'running locally (no test node is ready)' 'and the call can lower it'
stub 1 true '' 0 0
offload --offload sometimes; expect 95 'must be off, landing, heavy, busy, all or only' 'an unknown level is a usage error, exit 95'
offload --priority urgent; expect 95 'must be new, fix or land' 'an unknown priority is a usage error, exit 95'
manifest 'stage.unit.offload = maybe'
offload; expect 95 'must be never, heavy, always or only' "an unknown word for a stage is a usage error, exit 95"
# A stage marked only: the cluster or nothing, whatever the level, so a heavy stage never falls
# back on the machine it was meant to spare.
manifest 'offload = all' 'stage.unit.offload = only'
offload; on_cluster 'a stage marked only goes to the cluster'
PATHS=$SYS offload; expect 0 'running locally (no primary-facilitator command on PATH; stage.unit.offload = only holds only where' 'a contributor without primary-facilitator still runs a stage marked only, locally'
PATHS=$BIN:$SYS
offload --offload landing; on_cluster 'at every level but off'
stub 1 false 'no test node is ready' 0 0
offload; expect 94 'not run — no test node is ready' 'a stage marked only is not run locally when the cluster cannot be used'
ran_locally && bad 'and its local command did not run' || ok 'and its local command did not run'
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" status unit) >"$OUT" 2>&1; rc=$?
expect 0 '^not run (no test node is ready; stage.unit.offload = only)$' 'status says such a stage would not run, and why'
stub 1 true '' 0 0
stub 1 true '' 0 91
offload; expect 91 'the cluster failed (exit 91); this is not a verdict on the code' 'a failure of the cluster is not followed by a local run'
ran_locally && bad 'and nothing ran here' || ok 'and nothing ran here'
stub 1 true '' 0 0
ENVS=PRIMARY_FACILITATOR_OFFLOAD=off offload; expect 94 'not run — stage.unit.offload = only and offload is off' 'at level off from the session it is not run at all'
ran_locally && bad 'not even locally' || ok 'not even locally'
offload --offload off; expect 0 'running locally (--offload off overrules stage.unit.offload = only)' 'a person asking for off on the call runs it here, and is told'
echo change >"$TREE/uncommitted-file"
offload; expect 94 'not run — uncommitted changes' 'with uncommitted changes it refuses rather than test the tree here'
rm "$TREE/uncommitted-file"
manifest 'offload = landing' 'stage.unit.offload = heavy'
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" status unit) >"$OUT" 2>&1; rc=$?
expect 0 '^local (offload is landing (offload = landing in the manifest) and this is not a landing run)$' 'status for a stage says what decided'
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" status --offload heavy unit) >"$OUT" 2>&1; rc=$?
expect 0 '^cluster (stage.unit.offload = heavy)$' 'status takes the level of a call'
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" status --offload heavy pipeline) >"$OUT" 2>&1; rc=$?
expect 0 '^cluster (stage.pipeline.offload = heavy)$' 'status pipeline decides as the pipeline verb does: heavy unless marked'
git -C "$TREE" rm -rq .primary-facilitator; git -C "$TREE" -c user.name=t -c user.email=t@example.invalid commit -q -m 'no manifest'

# Stopped while the run executes: the run continues, and the helper says how to reach it.
stub 1 true '' 0 0 37
# exec: the subshell becomes the helper, so $! is the helper itself under every bash (3.2 too).
(cd "$TREE" && exec env PATH="$PATHS" bash "$HELPER" run unit -- true) >"$OUT" 2>&1 &
helper=$!
i=0; until grep -q 'on the cluster' "$OUT" 2>/dev/null || [ "$i" -ge 50 ]; do i=$((i + 1)); sleep 0.1; done
kill -TERM "$helper" 2>/dev/null
wait "$helper" 2>/dev/null; rc=$?
expect 130 'interrupted — run unit-abc1234-0f0f0f continues on the cluster: primary-facilitator wait' 'a stopped helper says the run continues and how to reach it'
i=0; while pgrep -f '^sleep 37' >/dev/null && [ "$i" -lt 30 ]; do i=$((i + 1)); sleep 0.1; done
pgrep -f '^sleep 37' >/dev/null && { pkill -f '^sleep 37'; bad 'a stopped helper left its follower running'; } || ok 'a stopped helper ends its follower and everything under it'
# Hung up (a dropped SSH session): the follower, in a group of its own, is ended as by a stop.
stub 1 true '' 0 0 38
(cd "$TREE" && exec env PATH="$PATHS" bash "$HELPER" run unit -- true) >"$OUT" 2>&1 &
helper=$!
i=0; until pgrep -f '^sleep 38' >/dev/null || [ "$i" -ge 50 ]; do i=$((i + 1)); sleep 0.1; done
kill -HUP "$helper" 2>/dev/null; wait "$helper" 2>/dev/null
i=0; while pgrep -f '^sleep 38' >/dev/null && [ "$i" -lt 30 ]; do i=$((i + 1)); sleep 0.1; done
pgrep -f '^sleep 38' >/dev/null && { pkill -f '^sleep 38'; bad 'a hung-up helper left its follower running'; } || ok 'a hung-up helper ends its follower'

# Several stages at once: each as `run` would, one verdict line each, the first failing code.
all() { (cd "$TREE" && env PATH="$PATHS" ${ENVS:-} bash "$HELPER" run-all "$@") >"$OUT" 2>&1; rc=$?; }
stub 1 true '' 0 0
ENVS=PRIMARY_FACILITATOR_OFFLOAD=off all one 'exit 0' two 'exit 3' three 'exit 5'
expect 3 'two: failed (exit 3)' 'run-all exits with the first failing stage, in the order named'
grep -q 'one: passed' "$OUT" && grep -q 'three: failed (exit 5)' "$OUT" && grep -q 'failed: two three' "$OUT" \
  && ok 'run-all prints a verdict line per stage and names the failed ones' || bad 'run-all prints a verdict line per stage and names the failed ones'
all one true two true
expect 0 'one: passed' 'run-all of committed stages passes when every stage passes'
[ "$(grep -c ': run .* on the cluster' "$OUT")" = 2 ] && ok 'each stage of run-all goes to the cluster' || bad 'each stage of run-all goes to the cluster'
stub 1 true '' 0 0 2
start=$(date +%s); all one true two true three true; took=$(( $(date +%s) - start ))
[ "$rc" = 0 ] && [ "$took" -lt 5 ] && ok 'run-all runs the stages side by side' || { echo "    (exit $rc, ${took}s)" >>"$OUT"; bad 'run-all runs the stages side by side'; }
stub 1 true '' 0 0
# pipeline: the commit through a pipeline of the cluster, else the local command.
pipe() {
  rm -f "$RAN"
  (cd "$TREE" && env PATH="$PATHS" "$@" bash "$HELPER" pipeline -- sh -c "echo local-run; touch '$RAN'") >"$OUT" 2>&1
  rc=$?
}
stub 1 true '' 0 0
pipe; expect 0 'stub pipeline request on the cluster' 'pipeline sends the commit through a pipeline at the default level'
! ran_locally || bad 'a pipeline that passed also ran the local command'
pipe STUB_PIPELINE_EXIT=3; expect 3 'stub pipeline request' "pipeline exits with the pipeline's verdict"
pipe STUB_PIPELINE_EXIT=94; expect 0 'running locally instead' 'a cluster with no pipeline for the project falls back to the local command'
pipe STUB_PIPELINE_EXIT=94 PRIMARY_FACILITATOR_OFFLOAD=only; expect 94 'not a verdict on the code' 'at level only, no pipeline is exit 94, not a local run'
pipe PRIMARY_FACILITATOR_OFFLOAD=heavy; expect 0 'stub pipeline request' 'a pipeline counts as heavy unless the manifest says otherwise'
pipe PRIMARY_FACILITATOR_OFFLOAD=off; expect 0 'local-run' 'at level off the pipeline is the local command'
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" pipeline) >"$OUT" 2>&1; rc=$?; expect 95 'usage: primary-facilitator.sh pipeline' 'pipeline without a local command is a usage error'

all one; expect 95 'usage: primary-facilitator.sh run-all' 'run-all without a command for each stage is a usage error'
all one true one true; expect 95 'stage one is named twice' 'run-all refuses a stage named twice'
all 'o ne' true; expect 95 'a stage name may hold' 'run-all refuses a stage name with a space'
stub 1 true '' 0 0 30
(cd "$TREE" && exec env PATH="$PATHS" bash "$HELPER" run-all one true two true) >"$OUT" 2>&1 &
helper=$!
i=0; until [ "$(grep -c ': run .* on the cluster' "$OUT" 2>/dev/null)" = 2 ] || [ "$i" -ge 50 ]; do i=$((i + 1)); sleep 0.1; done
stopped=$(date +%s)
kill -TERM "$helper" 2>/dev/null
wait "$helper" 2>/dev/null; rc=$?
expect 130 'continues on the cluster' 'a stopped run-all says its runs continue'
[ $(($(date +%s) - stopped)) -le 5 ] && ok 'a stopped run-all returns at once, not when its runs end' || bad 'a stopped run-all waited for its runs to end'
# With offload off each stage is a local command; a stop ends it, none is left running.
(cd "$TREE" && exec env PATH="$PATHS" PRIMARY_FACILITATOR_OFFLOAD=off bash "$HELPER" run-all one "sleep 41; true" two "sleep 41; true") >"$OUT" 2>&1 &
helper=$!
i=0; until [ "$(pgrep -f '^sleep 41' | wc -l)" -ge 2 ] || [ "$i" -ge 50 ]; do i=$((i + 1)); sleep 0.1; done
kill -TERM "$helper" 2>/dev/null; wait "$helper" 2>/dev/null
i=0; while pgrep -f '^sleep 41' >/dev/null && [ "$i" -lt 30 ]; do i=$((i + 1)); sleep 0.1; done
pgrep -f '^sleep 41' >/dev/null && { pkill -f '^sleep 41'; bad 'a stopped run-all left its local commands running'; } || ok 'a stopped run-all ends its local commands'
# A stage never waits on the terminal: its input is /dev/null.
# A stage never waits on input: its stdin is /dev/null, not the caller's (held open here).
started=$(date +%s)
ENVS=PRIMARY_FACILITATOR_OFFLOAD=off all one 'cat; echo read-done' < <(sleep 8)
expect 0 'one: passed' 'a local stage of run-all passes'
[ $(($(date +%s) - started)) -le 4 ] && ok 'a stage of run-all reads no input, so it cannot stop on the terminal' || bad 'a stage of run-all waited on its input'

# What it is, and where a stage would run.
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" version) >"$OUT" 2>&1; rc=$?
expect 0 '^primary-facilitator.sh [0-9][0-9.]* (contract 1)$' 'version names the helper and its contract'
stub 1 true '' 0 0
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
expect 0 '^cluster$' 'status names the cluster when it would be used'
(cd "$TREE" && env PATH="$SYS" bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
expect 0 '^local (no primary-facilitator command on PATH)$' 'status names the reason when it would not'
(cd "$TREE" && env PATH="$PATHS" PRIMARY_FACILITATOR_OFFLOAD=heavy bash "$HELPER" status pipeline) >"$OUT" 2>&1; rc=$?
expect 0 '^cluster' 'status pipeline counts a pipeline as heavy, as pipeline does'
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" run unit) >"$OUT" 2>&1; rc=$?
expect 95 'usage:' 'a call without a local command is a usage error, exit 95'

# A copy behind the kit the installation ships says so on status; the same, or an installation
# that names no kit, says nothing.
mine=$(sed -n 's/^KIT_VERSION=//p' "$HELPER")
(cd "$TREE" && env PATH="$PATHS" STUB_KIT=9.9.9 bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
expect 0 "this copy of the kit is $mine; the installed primary-facilitator ships 9.9.9: primary-facilitator project kit" 'status says when the installation ships a newer kit'
(cd "$TREE" && env PATH="$PATHS" STUB_KIT="$mine" bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
if [ "$rc" = 0 ] && ! grep -q 'copy of the kit' "$OUT"; then ok 'and nothing when it ships this one'; else bad 'status spoke of the kit when it is current'; fi
(cd "$TREE" && env PATH="$PATHS" bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
if [ "$rc" = 0 ] && ! grep -q 'copy of the kit' "$OUT"; then ok 'nor when the installation names no kit'; else bad 'status spoke of the kit of an installation that names none'; fi
(cd "$TREE" && env PATH="$PATHS" STUB_KIT=0.0.9 bash "$HELPER" status) >"$OUT" 2>&1; rc=$?
if [ "$rc" = 0 ] && ! grep -q 'copy of the kit' "$OUT"; then ok 'nor when the installation ships an older one: no downgrade is advised'; else bad 'status advised a downgrade of the kit'; fi
# discover may cross the network: status asks once, and at level off, or for a stage that stays
# here, not at all.
discovers() { rm -f "$BIN/discovers"; (cd "$TREE" && env PATH="$PATHS" STUB_KIT=9.9.9 bash "$HELPER" status "$@") >"$OUT" 2>&1; rc=$?; asked=$(cat "$BIN/discovers" 2>/dev/null | wc -l); }
discovers unit
[ "$rc" = 0 ] && [ "$asked" -eq 1 ] && ok 'status asks the installation once, the kit in the same call' || bad "status asked the installation $asked times, wanted 1"
discovers --offload off unit
[ "$rc" = 0 ] && [ "$asked" -eq 0 ] && ok 'at level off status never asks the installation' || bad "at level off status asked the installation $asked times"
discovers --offload landing unit
[ "$rc" = 0 ] && [ "$asked" -eq 0 ] && ok 'status asks nothing for a stage that stays local' || bad "status asked $asked times for a stage that stays local"

if [ "$failed" = 0 ]; then printf 'all %d checks passed\n' "$passed"; else printf '%d of %d checks FAILED\n' "$failed" "$((passed + failed))"; exit 1; fi
