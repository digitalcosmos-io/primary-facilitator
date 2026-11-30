#!/usr/bin/env bash
# Test of the consumer kit: what a project's verify command does with and without a usable
# facilitator. The facilitator is a stub `primary-facilitator` on PATH whose answers the test sets.
# shellcheck disable=SC2016  # make syntax written into a throwaway Makefile
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
KIT=$PWD/consumer
BIN=$PRIMARY_FACILITATOR_LOCAL_DIR/bin
RAN=$PRIMARY_FACILITATOR_LOCAL_DIR/local-ran
mkdir -p "$BIN"
SYS=/usr/bin:/bin

# stub DISCOVER_EXIT CONTRACT RUN_EXIT — a command that answers discover and run as told.
stub() {
  cat >"$BIN/primary-facilitator" <<STUB
#!/bin/sh
case \$1 in
  discover) printf '{\n "contract": $2,\n "usable": true,\n "reason": "the cluster does not answer"\n}\n'; exit $1 ;;
  run) echo "stub ran stage \$2 on the cluster"; exit $3 ;;
esac
STUB
  chmod 755 "$BIN/primary-facilitator"
}
verify() { rm -f "$RAN"; env PATH="$PATHS" PRIMARY_FACILITATOR_MODE="${EXECUTOR:-auto}" bash "$KIT/primary-facilitator.sh" run unit -- sh -c "echo local-run; touch '$RAN'; exit ${LOCAL_EXIT:-0}"; }
ran_locally() { [ -e "$RAN" ]; }

PATHS=$SYS
expect 0 'running locally (no primary-facilitator command on PATH)' 'without a facilitator the stage runs locally and says why' verify
ran_locally || fail "the local command did not run"
PATHS=$BIN:$SYS
stub 3 1 0
expect 0 'running locally (the cluster does not answer)' 'an installation that is not usable gives a local run with its reason' verify
stub 0 2 0
expect 0 'another contract' 'an installation speaking another contract is not used' verify
ran_locally || fail "the local command did not run"
stub 0 1 0
expect 0 'stub ran stage unit on the cluster' 'a usable installation runs the stage on the cluster' verify
! ran_locally || fail "the stage also ran locally"
ok 'a stage that ran on the cluster is not run locally as well'
stub 0 1 7
expect 7 'running on the cluster' "a failing stage fails with the stage's own exit code" verify
! ran_locally || fail "a red test was re-run locally"
ok 'a red test is never re-run locally'
stub 0 1 90
expect 0 'not the stage — running locally instead' 'a cluster failure falls back to a local run' verify
ran_locally || fail "no fallback after a cluster failure"
LOCAL_EXIT=5 expect 5 'local-run' "the fallback's verdict is the local command's" verify
EXECUTOR=cluster expect 90 'not a verdict on the code' 'PRIMARY_FACILITATOR_MODE=cluster returns the cluster failure and runs nothing locally' verify
! ran_locally || fail "cluster-only mode ran locally"
stub 3 1 0
EXECUTOR=cluster expect 3 'not run' 'PRIMARY_FACILITATOR_MODE=cluster refuses when nothing is usable' verify
stub 0 1 0
EXECUTOR=local expect 0 'local-run' 'PRIMARY_FACILITATOR_MODE=local never asks primary-facilitator' verify
! grep -q 'stub ran' "$OUT" || fail "local mode called the command"
ok 'local mode leaves primary-facilitator alone'
EXECUTOR=sometimes expect 2 'must be auto, local or cluster' 'an unknown executor is refused' verify
expect 0 '^cluster$' 'status names the cluster when it would be used' env PATH="$PATHS" bash "$KIT/primary-facilitator.sh" status
expect 0 '^local (no primary-facilitator command on PATH)$' 'status names the reason when it would not' env PATH="$SYS" bash "$KIT/primary-facilitator.sh" status

# The make fragment, in a throwaway project.
P=$PRIMARY_FACILITATOR_LOCAL_DIR/project
mkdir -p "$P/tools/primary-facilitator"
cp "$KIT/primary-facilitator.sh" "$KIT/primary-facilitator.mk" "$P/tools/primary-facilitator/"
printf 'include tools/primary-facilitator/primary-facilitator.mk\nverify-unit:\n\t@$(call on-primary-facilitator,unit,echo make-local-run)\n' >"$P/Makefile"
expect 0 'make-local-run' 'the make fragment runs the local command when nothing is usable' env PATH="$SYS" make -s -C "$P" verify-unit
expect 0 'stub ran stage unit' 'the make fragment runs the stage on the cluster when usable' env PATH="$PATHS" make -s -C "$P" verify-unit
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$KIT/okf-node.jsonld" || fail "the graph-node snippet is not valid JSON"
ok 'the graph-node snippet parses'
printf 'all %d checks passed\n' "$n"
