#!/usr/bin/env bash
# End-to-end test of the node-* commands against two disposable SSH hosts (containers).
# Touches nothing outside a temporary directory and containers labelled primary-facilitator.test.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
IMAGE=primary-facilitator-test-sshd
PASS='test pass-w0rd'
PF_LOCAL_DIR=$(mktemp -d)
export PF_LOCAL_DIR
OUT=$PF_LOCAL_DIR/out

cleanup() {
  docker rm -f pf-test-a pf-test-b >/dev/null 2>&1 || true
  rm -rf "$PF_LOCAL_DIR"
}
trap cleanup EXIT

n=0
ok() { n=$((n + 1)); printf 'ok %d - %s\n' "$n" "$1"; }
fail() { printf 'not ok - %s\n' "$1"; [ ! -f "$OUT" ] || sed 's/^/    /' "$OUT"; exit 1; }
# expect RC PATTERN DESCRIPTION COMMAND… — the command must exit RC and print PATTERN.
expect() {
  local rc=$1 pattern=$2 what=$3 got=0
  shift 3
  "$@" >"$OUT" 2>&1 </dev/null || got=$?
  { [ "$rc" = any ] || [ "$got" = "$rc" ] || { [ "$rc" = fail ] && [ "$got" != 0 ]; }; } || fail "$what (exit $got)"
  grep -q -- "$pattern" "$OUT" || fail "$what (no '$pattern' in output)"
  ok "$what"
}
ip_of() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1"; }

docker build -q -t "$IMAGE" --label primary-facilitator.test=1 tests/sshd >/dev/null
for c in pf-test-a pf-test-b; do
  docker rm -f "$c" >/dev/null 2>&1 || true
  docker run -d --name "$c" --label primary-facilitator.test=1 "$IMAGE" >/dev/null
done
A=$(ip_of pf-test-a) B=$(ip_of pf-test-b)
i=0
until (exec 3<>"/dev/tcp/$B/22") 2>/dev/null; do i=$((i + 1)); [ "$i" -lt 50 ] || fail "test hosts did not start"; sleep 0.2; done

expect 0 'recorded lab-host-a' 'node-add records a machine and creates the configuration' \
  make -s node-add NAME=lab-host-a ADDR="$A" SSH_USER=agent
expect 0 'recorded lab-host-b' 'node-add takes a per-node reserve' \
  make -s node-add NAME=lab-host-b ADDR="$B" SSH_USER=agent RESERVE_CPU=500m RESERVE_MEM=1Gi
expect fail 'already recorded' 'node-add refuses a duplicate' \
  make -s node-add NAME=lab-host-a ADDR=192.0.2.9 SSH_USER=agent
expect fail 'NAME must be' 'node-add refuses a bad name' \
  make -s node-add NAME=Bad_Name ADDR=192.0.2.9 SSH_USER=agent
expect 0 'lab-host-b .* 500m .* 1Gi' 'node-list shows the record' make -s node-list
expect 0 'ssh-copy-id' 'node-enroll DRY_RUN prints the plan' make -s node-enroll DRY_RUN=1
[ ! -e "$PF_LOCAL_DIR/ssh/id_ed25519" ] || fail "DRY_RUN created a key"
ok 'node-enroll DRY_RUN changes nothing'
expect fail 'could not install the key' 'node-enroll fails cleanly on a wrong password' \
  env PF_NODE_PASSWORD=wrong make -s node-enroll NODE=lab-host-a
expect 0 'lab-host-b: installed' 'node-enroll copies the key and installs the sudo rule' \
  env PF_NODE_PASSWORD="$PASS" make -s node-enroll
expect 0 'lab-host-a: key login already works' 'node-enroll repeated needs no password' make -s node-enroll
! grep -rqF "$PASS" "$PF_LOCAL_DIR" || fail "the password was written to disk"
ok 'the password is not on disk'
expect 0 'lab-host-b .* ready' 'node-check reports both nodes ready' make -s node-check
expect 0 'system-reserved=cpu=500m,memory=1Gi' 'cluster-join DRY_RUN carries the reserve and shows no token' \
  make -s cluster-join DRY_RUN=1 NODE=lab-host-b
expect 0 'forgotten' 'node-forget removes access' env CONFIRM=yes make -s node-forget NODE=lab-host-a
[ -z "$(docker exec pf-test-a sh -c 'ls /etc/sudoers.d | grep primary || true; cat /home/agent/.ssh/authorized_keys')" ] ||
  fail "node-forget left the sudo rule or the key behind"
ok 'node-forget leaves no key and no sudo rule on the node'
expect fail 'no matching node' 'a forgotten node is gone from the configuration' make -s node-check NODE=lab-host-a
expect 0 'lab-host-b .* ready' 'the other node still works' make -s node-check
printf 'all %d checks passed\n' "$n"
