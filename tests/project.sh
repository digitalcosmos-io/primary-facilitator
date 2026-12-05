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
printf 'all %d checks passed\n' "$n"
