#!/usr/bin/env bash
# End-to-end test of the node-* commands against two disposable SSH hosts (containers).
# Touches nothing outside a temporary directory and containers labelled primary-facilitator.test.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
IMAGE=primary-facilitator-test-sshd
PASS='test pass-w0rd'
# shellcheck source=tests/lib.sh
. tests/lib.sh

cleanup() {
  docker rm -f primary-facilitator-test-a primary-facilitator-test-b >/dev/null 2>&1 || true
  rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR"
}
trap cleanup EXIT

ip_of() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1"; }

docker build -q -t "$IMAGE" --label primary-facilitator.test=1 tests/sshd >/dev/null
for c in primary-facilitator-test-a primary-facilitator-test-b; do
  docker rm -f "$c" >/dev/null 2>&1 || true
  docker run -d --name "$c" --label primary-facilitator.test=1 "$IMAGE" >/dev/null
done
A=$(ip_of primary-facilitator-test-a) B=$(ip_of primary-facilitator-test-b)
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
expect 0 'reserve recorded as 2 CPU, 1Gi (was 500m, 1Gi)' 'node-reserve changes one value and keeps the other' make -s node-reserve NODE=lab-host-b RESERVE_CPU=2
expect 0 'lab-host-b .* 2 .* 1Gi' 'the new reserve is in the record' make -s node-list
expect fail 'must look like' 'node-reserve refuses a malformed value' make -s node-reserve NODE=lab-host-b RESERVE_MEM=lots
make -s node-reserve NODE=lab-host-b RESERVE_CPU=500m >/dev/null
expect 0 'ssh-copy-id' 'node-enroll DRY_RUN prints the plan' make -s node-enroll DRY_RUN=1 SUDO_RULE=1
[ ! -e "$PRIMARY_FACILITATOR_LOCAL_DIR/ssh/id_ed25519" ] || fail "DRY_RUN created a key"
ok 'node-enroll DRY_RUN changes nothing'
expect fail 'could not install the key' 'node-enroll fails cleanly on a wrong password' \
  env PRIMARY_FACILITATOR_NODE_PASSWORD=wrong make -s node-enroll NODE=lab-host-a
expect 0 'cluster-join will refuse' 'node-enroll copies the key and, by default, leaves sudo alone' \
  env PRIMARY_FACILITATOR_NODE_PASSWORD="$PASS" make -s node-enroll NODE=lab-host-a
[ -z "$(docker exec primary-facilitator-test-a sh -c 'ls /etc/sudoers.d | grep primary || true')" ] || fail "the sudo rule was installed without being asked for"
ok 'no sudo rule is installed unless asked for'
expect fail 'sudo asks for a password' 'node-check says a node without the rule cannot join' make -s node-check NODE=lab-host-a
expect 0 'lab-host-b: installed' 'node-enroll SUDO_RULE=1 installs the sudo rule' \
  env PRIMARY_FACILITATOR_NODE_PASSWORD="$PASS" make -s node-enroll SUDO_RULE=1
expect 0 'lab-host-a: key login already works' 'node-enroll repeated needs no password' make -s node-enroll
! grep -rqF "$PASS" "$PRIMARY_FACILITATOR_LOCAL_DIR" || fail "the password was written to disk"
ok 'the password is not on disk'
expect 0 'lab-host-b .* ready' 'node-check reports both nodes ready' make -s node-check
expect 0 'system-reserved=cpu=500m,memory=1Gi' 'cluster-join DRY_RUN carries the reserve and shows no token' \
  make -s cluster-join DRY_RUN=1 NODE=lab-host-b
expect 0 'registry.primary-facilitator.internal' 'cluster-join DRY_RUN maps the registry name to the primary' \
  make -s cluster-join DRY_RUN=1 NODE=lab-host-b PRIMARY_ADDR=192.0.2.1
expect 0 'http://192.0.2.1:5001' 'cluster-registry DRY_RUN plans the registry and the node mapping' \
  make -s cluster-registry DRY_RUN=1 PRIMARY_ADDR=192.0.2.1 REGISTRY_PORT=5001
! grep -q 'docker.io' "$OUT" || fail "nodes were pointed at an image cache nobody asked for"
ok 'without image_cache_port no node is pointed at a cache'
expect 0 'image-cache.yaml (port 5002' 'cluster-registry DRY_RUN plans the image cache when a port is set' \
  make -s cluster-registry DRY_RUN=1 PRIMARY_ADDR=192.0.2.1 IMAGE_CACHE_PORT=5002
grep -A3 'docker.io:' "$OUT" | grep -q 'http://192.0.2.1:5002' || fail "nodes are not pointed at the cache for public images"
ok 'with image_cache_port every node asks the cache for public images first'
expect 0 'lab-host-b: sudo -n systemctl poweroff' 'node-poweroff DRY_RUN plans every cluster node' make -s node-poweroff DRY_RUN=1
expect 0 'lab-host-a: sudo -n systemctl reboot' 'node-reboot DRY_RUN plans a reboot' make -s node-reboot DRY_RUN=1 NODE=lab-host-a
! grep -q 'lab-host-b' "$OUT" || fail 'NODE= did not limit the reboot'
ok 'NODE= limits the reboot to one machine'
expect fail 'cancelled\|no terminal\|tty' 'node-poweroff does nothing without a confirmation' make -s node-poweroff
MAC=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.MacAddress}}{{end}}' primary-facilitator-test-b)
[ "$(cat "$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes/lab-host-b.mac")" = "$MAC" ] || fail "node-check did not record the hardware address"
ok 'node-check records the hardware address of a machine'
expect 0 "wake.py $MAC" 'node-wake DRY_RUN plans a wake packet for the recorded address' make -s node-wake DRY_RUN=1 NODE=lab-host-b
[ "$(scripts/wake.py --hex 00:11:22:33:44:55)" = "ffffffffffff$(printf '001122334455%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)" ] || fail "the wake packet is malformed"
ok 'a wake packet is six 0xFF bytes and the address sixteen times'
expect 0 'forgotten' 'node-forget removes access' env CONFIRM=yes make -s node-forget NODE=lab-host-a
[ -z "$(docker exec primary-facilitator-test-a sh -c 'ls /etc/sudoers.d | grep primary || true; cat /home/agent/.ssh/authorized_keys')" ] ||
  fail "node-forget left the sudo rule or the key behind"
ok 'node-forget leaves no key and no sudo rule on the node'
expect fail 'no matching node' 'a forgotten node is gone from the configuration' make -s node-check NODE=lab-host-a
expect 0 'lab-host-b .* ready' 'the other node still works' make -s node-check
docker stop -t 1 primary-facilitator-test-b >/dev/null
expect fail 'add FORCE=1' 'cluster-leave refuses a machine it cannot reach' make -s cluster-leave NODE=lab-host-b
expect 0 'removed from the cluster without contacting it' 'cluster-leave FORCE=1 removes an unreachable machine from the cluster' make -s cluster-leave NODE=lab-host-b FORCE=1
printf 'lab-host-b True on - test\nlab-host-x True on - test\nlab-host-y False off poweroff test\nprimary True on - primary\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/cluster-state"
printf 'node lab-host-y 192.0.2.30 agent agent 1 2Gi\nnode lab-host-z 192.0.2.31 agent agent 1 2Gi\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/cluster.conf"
expect 0 'machines: 1 ready, 1 powered off, 1 not joined, 1 not recorded' 'the machines report compares the record with the cluster' \
  env PRIMARY_FACILITATOR_CLUSTER_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/cluster-state" scripts/cluster.sh machines
grep -q 'lab-host-y .*make node-wake' "$OUT" && grep -q 'lab-host-z .*make cluster-join NODE=lab-host-z' "$OUT" && grep -q 'lab-host-x .*not in the configuration' "$OUT" ||
  fail "the machines report does not say what to do about each machine"
ok 'each machine that is not simply working gets the command that fixes it'
printf 'all %d checks passed\n' "$n"
