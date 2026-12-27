#!/usr/bin/env bash
# Test of `primary-facilitator project audit` and `project kit` against a throwaway project: what
# keeps its work off the cluster, and putting the consumer kit into it. No cluster is contacted.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
CLI=$PWD/bin/primary-facilitator
CO=$PRIMARY_FACILITATOR_LOCAL_DIR/example-project
# The operator's own agent settings must not reach the test.
export HOME=$PRIMARY_FACILITATOR_LOCAL_DIR/home
mkdir -p "$HOME" "$CO/tools" "$CO/.claude"
unset PRIMARY_FACILITATOR_OFFLOAD PRIMARY_FACILITATOR_MODE # the caller's own level is not what is tested
in_project() { (cd "$CO" && "$CLI" "$@"); }
in_project_forced() { (cd "$CO" && PRIMARY_FACILITATOR_OFFLOAD=only "$CLI" "$@"); }
commit() { git -C "$CO" add -A && git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m "$1"; }
git -C "$CO" init -q -b main

cat >"$CO/Makefile" <<'MK'
test-e2e: ## browser tests against the local stack
	docker compose -f stack.yml run --rm e2e
test-unit:
	tools/unit.sh
check-docs:
	tools/docs.sh
stack-up:
	docker compose -f stack.yml up -d
MK
printf '#!/bin/sh\n# runs inside docker run, see the README\ndocker run --rm unit-image\n' >"$CO/tools/unit.sh"
printf '#!/bin/sh\n# docker run is not used here; this only mentions it\necho docs\n' >"$CO/tools/docs.sh"
commit init

expect 1 'no .primary-facilitator/project.conf' 'a project without a manifest is missing one, exit 1' in_project project audit
grep -q 'MISS  kit primary-facilitator.sh' "$OUT" || fail "a project without the kit must be told so"
grep -q 'test-e2e (Makefile, through the recipe)' "$OUT" || fail "a test target that runs compose itself is not found"
grep -q 'test-unit (Makefile, through tools/unit.sh)' "$OUT" || fail "a test target whose script starts a container is not found"
ok 'verification targets that start containers are named, with how'
! grep -q 'check-docs\|stack-up' "$OUT" || fail "a script that only mentions containers, or a target that is not verification, was counted"
ok 'a mention in a comment and a target that only starts the stack are not counted'

expect 0 'stage.test-e2e.command = make test-e2e-here' 'project suggest declares a stage for a target that starts containers' in_project project suggest
grep -q 'stage.test-unit.inner_docker = 1' "$OUT" || fail "a target whose script starts a container has no stage suggested"
grep -q '\$(call on-primary-facilitator,test-e2e,\$(MAKE) test-e2e-here)' "$OUT" || fail "the recipe that sends the target is not suggested"
grep -q '#   test-e2e-here:' "$OUT" || fail "the original recipe is not kept as <target>-here"
! grep -q 'check-docs\|stack-up' "$OUT" || fail "suggest names a target audit does not list"
[ -z "$(git -C "$CO" status --porcelain)" ] || fail "project suggest wrote in the project"
ok 'with the recipe split in two, and nothing written'
printf 'test-exec:\n\tdocker exec app-1 phpunit\n' >>"$CO/Makefile"; commit exec
expect 0 'look first: it runs a command in a container it does not start here' 'suggest says a docker exec needs its stack started in the job' in_project project suggest
git -C "$CO" reset -q --hard HEAD~1
expect 0 'added .*tools/primary-facilitator/primary-facilitator.sh' 'project kit puts the kit into a project without one' in_project project kit
for f in primary-facilitator.sh test-primary-facilitator.sh primary-facilitator.mk; do
  cmp -s "consumer/$f" "$CO/tools/primary-facilitator/$f" || fail "the kit's $f was not copied as it is"
done
[ -x "$CO/tools/primary-facilitator/primary-facilitator.sh" ] || fail "the helper is not executable"
ok 'the copies are the kit, the helper executable'
bash "$CO/tools/primary-facilitator/test-primary-facilitator.sh" >"$OUT" 2>&1 || fail "the copied suite does not pass"
ok 'the copied suite passes'

(cd "$CO" && "$CLI" project init >/dev/null)
cat >>"$CO/Makefile" <<'MK'
include tools/primary-facilitator/primary-facilitator.mk
verify-e2e:
	$(call on-primary-facilitator,e2e,$(MAKE) test-e2e)
MK
commit kit
expect 0 '1 make target(s) go through the helper' 'a wrapped target is counted' in_project project audit
grep -q 'ok    kit primary-facilitator.sh .*the same as this installation' "$OUT" || fail "a current kit must read as current"
! grep -q 'verify-e2e' "$OUT" || fail "a wrapped target must not be listed as starting containers here"
ok 'a target that goes through the helper is not listed'
# discover, which every agent may call, names the project's copy of the kit and whether it is
# the one this installation ships; read from the commit, as a client's request has no files.
shipped=$(sed -n 's/^KIT_VERSION=//p' consumer/primary-facilitator.sh)
in_project discover --field kit.shipped,kit.project,kit.path,kit.current >"$OUT" 2>&1 || true
[ "$(tr '\n' ' ' <"$OUT")" = "$shipped $shipped tools/primary-facilitator/primary-facilitator.sh true " ] || fail "discover does not name a current kit: $(tr '\n' ' ' <"$OUT")"
ok 'discover names the project'"'"'s copy of the kit and that it is current'
sed -i.bak 's/^KIT_VERSION=.*/KIT_VERSION=0.0.1/' "$CO/tools/primary-facilitator/primary-facilitator.sh" && rm -f "$CO/tools/primary-facilitator/primary-facilitator.sh.bak"
commit behind
in_project discover >"$OUT" 2>&1 || true
grep -q "kit: tools/primary-facilitator/primary-facilitator.sh is 0.0.1, this installation ships $shipped: primary-facilitator project kit" "$OUT" || fail "discover does not say the copy is behind: $(cat "$OUT")"
ok 'and says so when the copy is behind'
git -C "$CO" reset -q --hard HEAD~1

printf 'old helper\n' >"$CO/tools/primary-facilitator/primary-facilitator.sh"
commit stale
expect 1 'predates offload levels' 'a helper from before offload levels is missing, not merely different' in_project project audit
expect 0 'unchanged .*primary-facilitator.mk' 'project kit --dry-run shows what it would change' in_project project kit --dry-run
grep -q 'updated .*primary-facilitator.sh' "$OUT" && grep -q 'nothing written' "$OUT" || fail "the dry run does not name the stale file"
grep -qx 'old helper' "$CO/tools/primary-facilitator/primary-facilitator.sh" || fail "a dry run wrote"
ok 'and writes nothing'
expect 0 'updated .*primary-facilitator.sh' 'project kit updates a stale copy where it is' in_project project kit
cmp -s consumer/primary-facilitator.sh "$CO/tools/primary-facilitator/primary-facilitator.sh" || fail "the stale copy was not replaced"
ok 'the stale copy is replaced in place'

mkdir -p "$CO/make"
expect 0 'added .*make/primary-facilitator.mk' 'project kit --mk-dir puts the make fragment elsewhere' in_project project kit --mk-dir make
grep -qx 'PRIMARY_FACILITATOR_HELPER := tools/primary-facilitator/primary-facilitator.sh' "$CO/make/primary-facilitator.mk" ||
  fail "a fragment away from the helper must name the helper's path"
ok 'and points it at the helper'
git -C "$CO" rm -q tools/primary-facilitator/primary-facilitator.mk
sed 's|^include tools/primary-facilitator/primary-facilitator.mk|include make/primary-facilitator.mk|' "$CO/Makefile" >"$OUT.mk" && mv "$OUT.mk" "$CO/Makefile"
commit 'the fragment kept elsewhere'
expect 0 'ok    kit primary-facilitator.mk .*make/primary-facilitator.mk, the same as this installation' 'a fragment kept away from the helper reads as current' in_project project audit
expect 0 'unchanged .*make/primary-facilitator.mk' 'project kit finds a fragment kept elsewhere by itself' in_project project kit --dry-run
! grep -q 'added' "$OUT" || fail "project kit would put a second fragment beside the helper"
ok 'and puts no second one beside the helper'
printf '\n# changed in the project\n' >>"$CO/make/primary-facilitator.mk"
commit 'a changed fragment'
expect 0 'WARN  kit primary-facilitator.mk .*make/primary-facilitator.mk differs' 'a fragment changed in the project is still pointed out' in_project project audit
expect 0 'updated .*make/primary-facilitator.mk' 'and project kit brings it back where it is' in_project project kit

printf '{"env": {"PRIMARY_FACILITATOR_OFFLOAD": "only"}}\n' >"$CO/.claude/settings.local.json"
printf 'offload = landing\n' | cat - "$CO/.primary-facilitator/project.conf" >"$OUT.conf" && mv "$OUT.conf" "$CO/.primary-facilitator/project.conf"
expect any 'forced in settings .*PRIMARY_FACILITATOR_OFFLOAD' 'a level forced in agent settings is named' in_project project audit
grep -q 'WARN  offload .*landing' "$OUT" || fail "a level that keeps stages local is not pointed out"
ok 'a manifest level below all is pointed out'
grep -q 'forced in this shell' "$OUT" && fail "a level is reported as forced in a shell that sets none"
expect any 'forced in this shell .*PRIMARY_FACILITATOR_OFFLOAD=only' 'a level carried in the environment of the session is named' in_project_forced project audit
expect any '"rows"' 'project audit --json answers' in_project project audit --json
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["contract"] == 1 and isinstance(d["ready"], bool)' "$OUT" || fail "the json answer lacks contract or ready"
ok 'the json answer carries the contract and whether the project is ready'
# A target's name need not be a stage's: capitals and _ are none that a run accepts.
ODD=$PRIMARY_FACILITATOR_LOCAL_DIR/odd-project
mkdir -p "$ODD/.primary-facilitator" && git -C "$ODD" init -q -b main
printf 'test_API:\n\tdocker compose -f stack.yml run --rm api\n' >"$ODD/Makefile"
printf 'name = odd-project\nstage.test_API.command = make test_API\n' >"$ODD/.primary-facilitator/project.conf"
git -C "$ODD" add -A
in_odd() { (cd "$ODD" && "$CLI" "$@"); }
expect 0 'stage.test-api.command = make test_API-here' 'project suggest names a stage that can run' in_odd project suggest
expect 1 'MISS  stage names  *test_API: ' 'project audit lists a stage no run accepts' in_odd project audit
