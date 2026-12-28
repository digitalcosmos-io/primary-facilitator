#!/usr/bin/env bash
# Test of what a run cut into shards answers when part of it is gone, retried, evicted or refused: a pass
# is said, and stored, only when every shard passed. The cluster is tests/fake-kubectl.py.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
unset CLAUDE_CODE_SESSION_ID PRIMARY_FACILITATOR_RUNNER_ID PRIMARY_FACILITATOR_CLIENT PRIMARY_FACILITATOR_SESSION
T=${PRIMARY_FACILITATOR_LOCAL_DIR:?}
CO=$T/example-project
STATE=$T/state
export K=$T/cluster PRIMARY_FACILITATOR_NODES_FILE=$T/nodes FOLLOW_LOOK_SECONDS=1 PRIMARY_FACILITATOR_WAITING=0
mkdir -p "$K" "$CO" "$T/bin" "$STATE/images"
printf 'lab-host-a 2000 3000 2000 3000\n' >"$PRIMARY_FACILITATOR_NODES_FILE"
echo secret >"$STATE/kubeconfig"
echo primary-facilitator/example-project-runner:abc123 >"$STATE/images/example-project"
ln -s "$PWD/tests/fake-kubectl.py" "$T/bin/kubectl"
export PATH=$T/bin:$PATH PRIMARY_FACILITATOR_PROFILE=$T/profile.conf
git -C "$CO" init -q -b main
cat >"$PRIMARY_FACILITATOR_PROFILE" <<F
name = example-project
checkout = $CO
repository = https://example.invalid/example-org/example-project.git
stage.cut.command = make cut
stage.cut.cpus = 1
stage.cut.memory = 1Gi
stage.cut.shards = 2
stage.halt.command = make halt
stage.halt.cpus = 1
stage.halt.memory = 1Gi
stage.halt.shards = 2
stage.halt.on_shard_failure = stop
stage.grow.command = make grow
stage.grow.shards = 2
stage.grow.size.small.cpus = 1
stage.grow.size.small.memory = 1Gi
stage.grow.size.large.cpus = 2
stage.grow.size.large.memory = 9Gi
stage.lint.command = make lint
stage.lint.cpus = 1
stage.lint.memory = 1Gi
F
new_commit() { git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m next; SHA=$(git -C "$CO" rev-parse HEAD); }
until_true() { local _; for _ in $(seq 1 150); do ! "$@" || return 0; sleep 0.2; done; return 1; }
gone() { [ ! -e "$K/$1" ]; }
submit() { WAIT=0 STAGE=$1 scripts/test.sh run | sed -n 's/^\[\([a-z0-9-]*\)\] submitted: .*/\1/p' | tail -n 1 | sed -E 's/-s[0-9]+$//'; }
wait_for() { RUN=$1 scripts/test.sh wait; }
unstored() { [ ! -e "$STATE/verdicts/example-project/$1/$SHA" ] || fail "$2: a pass was stored"; ok "$2: no pass is stored"; }
kept_end() { grep -qE "\[$1\] (PASSED|FAILED|STOPPED|CANCELLED)" "$STATE/keepers/example-project/$1.log"; }

new_commit
R=$(submit cut)
echo 'Failed 137 OOMKilled' >"$K/$R-s1.phase"
echo Succeeded >"$K/$R-s2.phase"
until_true kept_end "$R" && gone "$R-s1" && [ -e "$K/$R-s2" ] || { cat "$STATE/keepers/example-project/$R.log"; fail "the shard killed for memory is not gone"; }
expect 93 "\[$R\] FAILED with exit code 93" 'a run one of whose shards is gone without a verdict has none' wait_for "$R"
unstored cut 'one shard gone, the other passed'

new_commit
R=$(submit cut)
echo Succeeded >"$K/$R-s1.phase"
echo 'Failed 2' >"$K/$R-s2.phase"
until_true kept_end "$R" || fail "the primary's follower did not end"
rm -f "${K:?}/${R:?}-s2" "${K:?}/${R:?}-s2.phase"
expect 2 "\[$R\] FAILED with exit code 2" 'a red shard the cluster has dropped is still red' wait_for "$R"
unstored cut 'a red shard dropped'

new_commit
R=$(submit cut)
echo Succeeded >"$K/$R-s1.phase"
expect 0 "\[$R-s1\] PASSED" 'one shard can be waited for by itself' wait_for "$R-s1"
unstored cut 'one shard waited for'
touch "$K/.down"
wait_for "$R" >"$T/wait.out" 2>&1 &
W=$!
sleep 4
kill -0 "$W" 2>/dev/null || { cat "$T/wait.out"; fail "a cluster that did not answer was read as a run that is gone"; }
ok 'while the cluster does not answer, a wait goes on'
rm -f "${K:?}/.down"
echo Succeeded >"$K/$R-s2.phase"
wait "$W" || { cat "$T/wait.out"; fail "the wait did not end with the run's pass"; }
grep -q "\[$R\] PASSED, all 2 shards" "$T/wait.out" || fail "the pass is not that of both shards"
[ -e "$STATE/verdicts/example-project/cut/$SHA" ] || fail "a pass of every shard was not stored"
ok 'and a pass of every shard is stored'

# Killed for memory and submitted again at the next size: the new job takes the shard's place.
new_commit
STAGE=grow scripts/test.sh run >"$T/run.out" 2>&1 &
W=$!
until_true grep -q 's2\] submitted' "$T/run.out" || { cat "$T/run.out"; fail "the run was not submitted"; }
R=$(sed -n 's/^\[\(grow-[0-9a-f-]*\)-s2\] submitted: .*/\1/p' "$T/run.out")
echo 'Failed 137 OOMKilled' >"$K/$R-s1.phase"
until_true grep -q 'submitted again at size large' "$T/run.out" || { cat "$T/run.out"; fail "the killed shard was not submitted again"; }
N=$(sed -n 's/^\[\([a-z0-9-]*\)\] submitted again.*/\1/p' "$T/run.out")
echo Succeeded >"$K/$N.phase"
echo 'Failed 2' >"$K/$R-s2.phase"
rc=0; wait "$W" || rc=$?
[ "$rc" = 2 ] || { cat "$T/run.out"; fail "a red shard beside a retried one ended $rc"; }
ok 'a red shard beside one that was submitted again is the verdict'
expect 2 "\[.*\] FAILED with exit code 2" 'a later wait says the same' wait_for "$R"
unstored grow 'one retried, one red'
echo Succeeded >"$K/$R-s2.phase"
expect 0 'PASSED, all 2 shards' 'the retried shard counts in the place of the killed one' wait_for "$R"

# on_shard_failure = stop: a shard lost with its node is not a red one.
new_commit
R=$(submit halt)
wait_for "$R" >"$T/wait.out" 2>&1 &
W=$!
echo Running | tee "$K/$R-s1.phase" >"$K/$R-s2.phase"
touch "$K/$R-s2.evicted"
sleep 7
[ -e "$K/$R-s1" ] || fail "a shard was stopped because another was lost with its node"
ok 'a shard lost with its node stops no other'
echo Succeeded >"$K/$R-s2.phase"
echo 'Failed 2' >"$K/$R-s1.phase"
rc=0; wait "$W" || rc=$?
[ "$rc" = 2 ] || { cat "$T/wait.out"; fail "the red shard was not the verdict ($rc)"; }
unstored halt 'one lost and started again, one red'
new_commit
R=$(submit halt)
wait_for "$R" >"$T/wait.out" 2>&1 &
W=$!
echo Running >"$K/$R-s1.phase"
echo 'Failed 2' >"$K/$R-s2.phase"
rc=0; wait "$W" || rc=$?
[ "$rc" = 2 ] && gone "$R-s1" || { cat "$T/wait.out"; fail "a red shard did not stop the other ($rc)"; }
ok 'a red one still does'
expect 2 "\[$R\] FAILED with exit code 2" 'and a later wait is red too' wait_for "$R"

# Refused by the cluster: nothing of the run is left, and it is no verdict.
new_commit
echo -s2 >"$K/.refuse"
expect 96 'was not accepted by the cluster' 'a run the cluster does not take ends with 96' env STAGE=cut scripts/test.sh run
[ -z "$(find "$K" -name "cut-${SHA:0:7}-*")" ] || fail "a shard of the refused run stayed"
ok 'and leaves none of its shards behind'
rm -f "${K:?}/.refuse"

# A cancel after the end changes nothing.
R=$(submit lint)
echo 'Failed 2' >"$K/$R.phase"
until_true kept_end "$R" || fail "the primary's follower did not end"
expect 0 'has ended already' 'cancelling a run that has ended says so' env RUN="$R" scripts/test.sh cancel
expect 2 "\[$R\] FAILED with exit code 2" 'and its verdict stays' wait_for "$R"

# The collector looks at the whole run: a waiting shard of a run that has started is left.
new_commit
export ABANDONED_MINUTES=1 ABANDONED_UNIT_SECONDS=2
R=$(submit cut)
echo Running >"$K/$R-s1.phase"
wait_for "$R" >"$T/wait.out" 2>&1 &
until_true test -d "$STATE/followers/example-project/$R" || fail "the follower did not start"
kill -9 "$(ls "$STATE/followers/example-project/$R")"
echo Succeeded >"$K/$R-s1.phase"
sleep 8
[ -e "$K/$R-s2" ] || fail "a waiting shard of a run that had started was collected"
ok 'a waiting shard of a run that has started is not collected'
echo Succeeded >"$K/$R-s2.phase"
until_true kept_end "$R" || fail "the primary's follower did not end"

# Without its cluster a follower ends.
new_commit
R=$(submit lint)
wait_for "$R" >"$T/wait.out" 2>&1 &
W=$!
sleep 2
rm -f "${STATE:?}/kubeconfig"
rc=0; wait "$W" || rc=$?
[ "$rc" = 93 ] && grep -q 'no longer has a cluster' "$T/wait.out" || { cat "$T/wait.out"; fail "a follower outlived its cluster ($rc)"; }
ok 'a follower ends when this machine has no cluster any more'
echo secret >"$STATE/kubeconfig"
# ---- the image is the request's own, whatever another branch had built since
field() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$K/$1" "$2"; }
new_commit
R=$(PRIMARY_FACILITATOR_RUN_IMAGE=primary-facilitator/example-project-runner:mine submit lint)
[ "$(field "$R" image)" = primary-facilitator/example-project-runner:mine ] || fail "the job runs in $(field "$R" image), not in the image prepared for its commit"
ok 'a job runs in the image prepared for its own request'
[ "$(cat "$STATE/keepers/example-project/$R.image")" = primary-facilitator/example-project-runner:mine ] || fail "the run's image was not kept"
ok 'and the image is kept with the run, for submitting it again'
echo Succeeded >"$K/$R.phase"
until_true kept_end "$R" || fail "the run did not end"

# ---- a follower lost with a restart of the primary
followers_of() { local f; for f in /proc/[0-9]*/environ; do { grep -qzx "RUN=$1" "$f" && printf '%s ' "$(cut -d/ -f3 <<<"$f")"; } 2>/dev/null || true; done; }
recorded() { grep -q "	$1	.*	passed	" "$STATE/benchmarks/example-project/runs.tsv" 2>/dev/null; }
new_commit
R=$(submit lint)
sleep 1
P=$(followers_of "$R")
[ -n "$P" ] || fail "the run has no follower to lose"
# shellcheck disable=SC2086 # process ids of this test's own run
kill -TERM $P 2>/dev/null || true
until_true eval '[ -z "$(followers_of "$R")" ]' || fail "the follower did not end"
echo Succeeded >"$K/$R.phase"
scripts/test.sh status >/dev/null 2>"$T/revive.err"
! grep -q "lost its follower" "$T/revive.err" || fail "a run of the last minute was taken for one without a follower"
ok 'a run submitted a moment ago is left to its own follower'
touch -d '5 minutes ago' "$STATE/keepers/example-project/$R.conf"
scripts/test.sh status >/dev/null 2>"$T/revive.err"
grep -q "\[$R\] had lost its follower" "$T/revive.err" || fail "the lost follower was not started again: $(cat "$T/revive.err")"
until_true recorded "$R" || { cat "$STATE/keepers/example-project/$R.log"; fail "the run was not recorded after all"; }
# The follower records the run first and stores the pass after: the pass is waited for as well
# (met: this check, made at once, failed in three of five runs of an unchanged tree).
until_true eval '[ -e "$STATE/verdicts/example-project/lint/$SHA" ]' || fail "its pass was not stored"
ok 'a run whose follower ended with the primary is followed again, recorded and its pass stored'
until_true eval '[ -z "$(followers_of "$R")" ]' || fail "the follower did not end"
scripts/test.sh status >/dev/null 2>"$T/revive.err"
! grep -q "lost its follower" "$T/revive.err" || fail "a recorded run was followed again"
ok 'and not once more when it is recorded'
printf 'all %d checks passed\n' "$n"
