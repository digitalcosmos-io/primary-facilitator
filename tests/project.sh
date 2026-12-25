#!/usr/bin/env bash
# Test of the project-* commands against a throwaway checkout. No cluster is contacted.
# shellcheck disable=SC2016  # make syntax written into a throwaway Makefile
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
CO=$PRIMARY_FACILITATOR_LOCAL_DIR/checkout
P=$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf

mkdir -p "$CO/.claude/commands" "$CO/tools"
git -C "$CO" init -q -b main
git -C "$CO" remote add origin https://example.invalid/example-org/example-project.git
printf 'doctor:\n\t@true\ntest-unit:\n\t@true\n' >"$CO/Makefile"
printf 'app/.env\n' >"$CO/.gitignore"
: >"$CO/.claude/commands/work-next-item.md"

expect fail 'no project registered' 'project-check without a project says what to run' make -s project-check
expect fail 'not a git checkout' 'project-add refuses a checkout that is not one' \
  make -s project-add NAME=example-project CHECKOUT="$PRIMARY_FACILITATOR_LOCAL_DIR/nowhere"
expect 0 'create' 'project-add DRY_RUN prints the plan' make -s project-add NAME=example-project CHECKOUT="$CO" DRY_RUN=1
[ ! -e "$P" ] || fail "DRY_RUN created the profile"
ok 'project-add DRY_RUN changes nothing'
expect 0 'created' 'project-add creates the profile' make -s project-add NAME=example-project CHECKOUT="$CO"
grep -q '^repository = https://example.invalid/example-org/example-project.git$' "$P" || fail "repository not taken from the checkout"
ok 'project-add takes the repository from the checkout'
expect fail 'already exists' 'project-add refuses to overwrite' make -s project-add NAME=example-project
expect 0 'example-project .* 2 ' 'project-list shows it with its stages' make -s project-list
expect fail 'MISS .*stage:integration' 'project-check fails a stage whose command does not exist' make -s project-check
grep -q 'MISS .*secret:app-env' "$OUT" || fail "a missing secret file was not reported"
ok 'project-check reports a missing secret file'
{ grep -q 'ok .*loop-prompt' "$OUT" && grep -q 'gap .*directed-prompt' "$OUT"; } || fail "prompts were not judged against the checkout"
ok 'project-check tells a provided prompt from a missing one'
grep -q 'warn .*setup' "$OUT" || fail "a missing setup command should warn"
ok 'project-check only warns about the setup command'
printf 'test-integration:\n\t@true\n' >>"$CO/Makefile"
printf 'SECRET_VALUE=do-not-print\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/secrets/example-project/example.env"
expect 0 'meets the required part' 'project-check passes once the gaps are closed' make -s project-check
expect 0 'namespace primary-facilitator-example-project' 'project-sync DRY_RUN plans namespace, quota and secrets' make -s project-sync DRY_RUN=1
grep -q 'app-env' "$OUT" || fail "the secret was not planned"
! grep -q 'do-not-print' "$OUT" || fail "a secret value was printed"
ok 'project-sync DRY_RUN names the secret and prints no value'
sed -i.bak '/^image_setup =/d; /^fetch_depth =/d' "$P"
expect 0 'warn .*profile-keys .*fetch_depth image_setup' 'project-check names keys a profile from an older template lacks' make -s project-check
mv "$P.bak" "$P"
printf 'stage.envprefix.command = MODE=local JOBS=${CPUS:-2} make test-unit\nstage.envprefix.cpus = 1\nstage.envprefix.memory = 1Gi\n' >>"$P"
expect 0 'ok .*stage:envprefix' 'project-check finds the command after leading NAME=value assignments' make -s project-check
sed -i.bak '/^stage\.envprefix\./d' "$P" && rm -f "$P.bak"
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 500 6000\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/nodes"
expect 0 'small=2/4Gi, large=6/10Gi; the smallest fits on every node' 'project-check sizes a stage against the cluster' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" make -s project-check
expect 0 'integration .* large .* 1/2 .*gets this' 'project-capacity picks the largest size that fits a free node' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" make -s project-capacity
printf 'lab-host-a 7000 13000 1000 13000\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/nodes"
expect 0 'integration .* small .*would queue' 'project-capacity queues at the smallest size when nothing is free' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" make -s project-capacity
# Capacity a stage leaves idle whatever is free: a node none of its sizes fits, and the primary
# when it takes test jobs but not this one.
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 1500 3000 1500 3000\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/nodes"
expect 0 'integration never runs on lab-host-b: its smallest size (small, 2 CPU / 4Gi) is more than the node offers (1.5 CPU / 2.9Gi)' \
  'project-capacity names the node no size of a stage fits' env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" make -s project-capacity
! grep -q 'never runs on lab-host-a' "$OUT" || fail "a node a stage fits is named as never used"
ok 'project-capacity says nothing of a node the stage can use'
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 3500 6000\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/nodes"
expect 0 'integration never runs on lab-host-a: it starts containers, and the primary takes such a stage only with primary_privileged_jobs = 1' \
  'project-capacity names the primary as closed to a stage that starts containers' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" PRIMARY_SCHEDULABLE=1 PRIMARY_FACILITATOR_PRIMARY_NODE=lab-host-a make -s project-capacity
grep -q 'integration .* large .* 0/1 .*fits on no node, ever' "$OUT" || fail "the room of a primary closed to the stage is counted for it: $(grep '^integration' "$OUT")"
ok 'project-capacity does not count the room of a primary the stage may not use'
! grep -q 'unit never runs on' "$OUT" || fail "a stage without containers is said to stay off the primary"
ok 'project-capacity leaves the primary open to a stage without containers'
expect 0 'integration .* large .* 1/2 ' 'with primary_privileged_jobs = 1 the stage counts the primary' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" PRIMARY_SCHEDULABLE=1 PRIMARY_PRIVILEGED_JOBS=1 PRIMARY_FACILITATOR_PRIMARY_NODE=lab-host-a make -s project-capacity
! grep -q 'never runs on' "$OUT" || fail "a primary open to the stage is still named: $(grep 'never runs on' "$OUT")"
ok 'and no node is named as never used'
expect 0 'integration .* large .* 1/2 ' 'a primary that is not among the nodes (still closed to test jobs) is named nowhere' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" PRIMARY_SCHEDULABLE=1 PRIMARY_FACILITATOR_PRIMARY_NODE=lab-host-c make -s project-capacity
! grep -q 'never runs on' "$OUT" || fail "a primary that offers nothing is named: $(grep 'never runs on' "$OUT")"
ok 'and closes no node to any stage'
# A stage kept to some nodes by its node_label: the room of the others is not its room.
cp "$P" "$P.label"
echo 'stage.integration.node_label = disk=fast' >>"$P"
expect 0 'integration never runs on lab-host-a: ' 'project-capacity names a node that lacks the node_label of a stage' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" PRIMARY_FACILITATOR_LABELLED_NODES='lab-host-b ' make -s project-capacity
grep -q 'integration .* small .* 1/1 .*gets this' "$OUT" || fail "the room of a node without the label is counted: $(grep '^integration' "$OUT")"
ok 'and chooses the size from the nodes that carry it'
grep -q 'unit .*/2 ' "$OUT" || fail "a stage without a node_label lost a node"
ok 'a stage without a node_label keeps every node'
echo 'stage.elsewhere.node_label = disk=fast' >>"$P"
expect 0 'elsewhere .*no size in this profile' 'a stage the profile only adds a node_label to does not end project-capacity' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" PRIMARY_FACILITATOR_LABELLED_NODES='lab-host-b ' make -s project-capacity
mv "$P.label" "$P"
printf 'lab-host-a 1000 2000 1000 2000\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/nodes"
expect fail 'fits on no node' 'project-check fails a stage no node can ever hold' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/nodes" make -s project-check
sed -i.bak 's|^pipeline_source =.*|pipeline_source = primary|' "$P"
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images" && echo 'primary-facilitator/example-project-runner:abc123' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project"
expect 0 'read-only git service' 'project-sync DRY_RUN plans the source service for pipeline_source = primary' make -s project-sync DRY_RUN=1
printf 'show-env:\n\t@echo "seen: [$(NAME)] [$(STAGE)] [$(DRY_RUN)]"\n' >>"$CO/Makefile"
sed -i.bak 's|^doctor =.*|doctor = make show-env|' "$P"
NAME=leaked STAGE=leaked expect any 'ok .*doctor' "project-check still resolves the project's command" make -s project-check
(cd "$CO" && NAME=leaked STAGE=leaked DRY_RUN=1 bash -c '. "$0/scripts/lib/common.sh"; make -s show-env' "$OLDPWD") >"$OUT" 2>&1 || true
grep -q 'seen: \[\] \[\] \[\]' "$OUT" || fail "the operator's make variables leaked into a program the scripts started: $(cat "$OUT")"
ok "the operator's variables are not handed on to other programs"
# A manifest comes with a commit: a source outside the project's secrets is refused, not read.
for bad in ../../ssh/fleet_ed25519 /etc/hostname; do
  printf 'name = example-reach\nsecret_file.reach.source = %s\nsecret_file.reach.target = x\n' "$bad" >"$PRIMARY_FACILITATOR_LOCAL_DIR/reach.conf"
  expect fail 'must name a file under' "a secret file that points to $bad is refused" \
    env PRIMARY_FACILITATOR_PROFILE="$PRIMARY_FACILITATOR_LOCAL_DIR/reach.conf" DRY_RUN=1 scripts/project.sh sync
done
printf 'all %d checks passed\n' "$n"
