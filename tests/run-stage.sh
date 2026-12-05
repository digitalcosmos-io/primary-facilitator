#!/usr/bin/env bash
# Test of runners/image/run-stage.sh, the one thing a job runs, outside a cluster: a local
# repository as the source and a stand-in for the job's Docker daemon. What happened to the
# stage's own containers is told after a red stage, also when the stage removed them.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
SRC=$PRIMARY_FACILITATOR_LOCAL_DIR/source BIN=$PRIMARY_FACILITATOR_LOCAL_DIR/bin
mkdir -p "$SRC" "$BIN"
git -C "$SRC" init -q -b main
git -C "$SRC" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m one

# The stand-in daemon: `events` reports what the scenario wrote, `inspect` knows only kept names.
cat >"$BIN/docker" <<'D'
#!/usr/bin/env bash
case $1 in
  info) exit 0 ;;
  events) cat "$SCENARIO/events"; exec sleep 60 ;;
  inspect) grep -qx "$2" "$SCENARIO/kept" 2>/dev/null || exit 1
           [ "${3:-}" != --format ] || echo "state=exited exit=137 oom_killed=true memory_limit=1073741824" ;;
  logs) echo "last words of ${*: -1}" ;;
esac
D
chmod +x "$BIN/docker"
stage() { # stage SCENARIO COMMAND
  (export SCENARIO=$PRIMARY_FACILITATOR_LOCAL_DIR/$1 PATH="$BIN:$PATH" DOCKER_HOST=unix:///nowhere \
     PRIMARY_FACILITATOR_REPOSITORY=$SRC PRIMARY_FACILITATOR_REF=main PRIMARY_FACILITATOR_STAGE=s \
     PRIMARY_FACILITATOR_COMMAND="sleep 1; $2" PRIMARY_FACILITATOR_CHECKOUT=$PRIMARY_FACILITATOR_LOCAL_DIR/checkout
   bash runners/image/run-stage.sh)
}
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/oom" "$PRIMARY_FACILITATOR_LOCAL_DIR/gone" "$PRIMARY_FACILITATOR_LOCAL_DIR/own"
printf 'oom app-1 exit=\ndie app-1 exit=137\ndie db-1 exit=0\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/oom/events"
echo app-1 >"$PRIMARY_FACILITATOR_LOCAL_DIR/oom/kept"
printf 'die app-1 exit=2\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/gone/events"
printf 'die db-1 exit=0\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/own/events"

expect 1 'app-1: state=exited exit=137 oom_killed=true' 'a red stage names a container killed for memory, with its state' stage oom 'exit 1'
grep -q 'app-1| last words of app-1' "$OUT" || fail "the last lines of the container that died are not shown"
! grep -q 'db-1:' "$OUT" || fail "a container that ended well is reported as ending badly"
ok 'with its last lines, and not the one that ended well'
expect 2 'app-1: already removed by the stage' 'a container the stage removed is still named from its events' stage gone 'exit 2'
grep -q 'die app-1 exit=2' "$OUT" || fail "the event of the removed container is not shown"
ok 'with how it ended'
expect 3 'no container of this stage ended badly' 'a red stage whose containers ended well says the failure is its own' stage own 'exit 3'
expect 0 'finished with exit code 0' 'a green stage passes' stage own 'true'
! grep -q 'ended badly' "$OUT" || fail "a green stage with no kill reports containers"
ok 'and says nothing of its containers'
expect 0 'app-1: state=exited' 'a green stage still names a container killed for memory' stage oom 'true'
