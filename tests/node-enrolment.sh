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
# The primary closed to test jobs, by default; taking them, it keeps a reserve, maps the registry
# name as a node does, and has the taint it was made with taken off.
expect 0 'node-taint: \["CriticalAddonsOnly=true:NoExecute"\]' 'cluster-init DRY_RUN closes the primary to test jobs by default' \
  make -s cluster-init DRY_RUN=1 PRIMARY_ADDR=192.0.2.1
grep -q 'taint node <primary> --overwrite CriticalAddonsOnly=true:NoExecute' "$OUT" && ! grep -q 'system-reserved' "$OUT" && ! grep -q 'registries.yaml' "$OUT" ||
  fail "a primary closed to test jobs is not tainted again, or is given a reserve or a registry mapping"
ok 'and puts the taint back on a primary that had it taken off'
expect 0 'system-reserved=cpu=2,memory=4Gi' 'cluster-init DRY_RUN with primary_schedulable = 1 keeps a reserve for the cluster' \
  make -s cluster-init DRY_RUN=1 PRIMARY_ADDR=192.0.2.1 PRIMARY_SCHEDULABLE=1
! grep -q 'node-taint' "$OUT" && grep -q 'CriticalAddonsOnly=true:NoExecute-' "$OUT" && grep -q 'registries.yaml' "$OUT" && grep -q 'http://192.0.2.1:5000' "$OUT" ||
  fail "a primary taking tests keeps its taint, or has no registry mapping"
ok 'takes the taint off the existing node and maps the registry name on the primary'
expect fail 'primary_reserve_memory must look like 4Gi' 'a reserve that is not a size is refused' \
  make -s cluster-init DRY_RUN=1 PRIMARY_ADDR=192.0.2.1 PRIMARY_SCHEDULABLE=1 PRIMARY_RESERVE_MEMORY=lots
expect fail 'primary_schedulable must be 0 or 1' 'primary_schedulable takes 0 or 1' make -s cluster-init DRY_RUN=1 PRIMARY_ADDR=192.0.2.1 PRIMARY_SCHEDULABLE=yes
expect 0 'kubectl drain lab-host-b' 'cluster-upgrade DRY_RUN drains each node before upgrading it' \
  make -s cluster-upgrade DRY_RUN=1 K3S_VERSION=v1.33.2+k3s1
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state" && echo v1.33.1+k3s1 >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/k3s-version"
expect fail 'cannot go back' 'cluster-upgrade refuses an older version' make -s cluster-upgrade DRY_RUN=1 K3S_VERSION=v1.32.9+k3s1
expect fail 'skips a minor version' 'cluster-upgrade refuses to skip a minor version' make -s cluster-upgrade DRY_RUN=1 K3S_VERSION=v1.35.0+k3s1
expect 0 "INSTALL_K3S_VERSION='v1.34.0+k3s1' sh -s - agent" 'cluster-upgrade takes the next minor version' \
  make -s cluster-upgrade DRY_RUN=1 K3S_VERSION=v1.34.0+k3s1 NODE=lab-host-b
rm -f "$PRIMARY_FACILITATOR_LOCAL_DIR/state/k3s-version"
expect 0 'http://192.0.2.1:5001' 'cluster-registry DRY_RUN plans the registry and the node mapping' \
  make -s cluster-registry DRY_RUN=1 PRIMARY_ADDR=192.0.2.1 REGISTRY_PORT=5001
! grep -q 'docker.io' "$OUT" || fail "nodes were pointed at an image cache nobody asked for"
ok 'without image_cache_port no node is pointed at a cache'
expect 0 'image-cache.yaml (port 5002' 'cluster-registry DRY_RUN plans the image cache when a port is set' \
  make -s cluster-registry DRY_RUN=1 PRIMARY_ADDR=192.0.2.1 IMAGE_CACHE_PORT=5002
grep -A3 'docker.io:' "$OUT" | grep 'http://192.0.2.1:5002' >/dev/null || fail "nodes are not pointed at the cache for public images"
ok 'with image_cache_port every node asks the cache for public images first'
expect 0 'sysbench cpu' 'node-benchmark DRY_RUN says what it would measure' make -s node-benchmark DRY_RUN=1 NODE=lab-host-a
expect fail 'not installed there: sysbench fio' 'node-benchmark names the tools a machine lacks and installs nothing' make -s node-benchmark NODE=lab-host-a
expect 0 'no machine has been benchmarked yet' 'node-benchmark SHOW=1 says when there is nothing recorded' make -s node-benchmark SHOW=1
# fans: a made-up controller on one host; the other has none
docker exec primary-facilitator-test-b sh -c 'mkdir -p /tmp/fans && cd /tmp/fans && echo 1200 >fan1_min && echo 1900 >fan1_max && echo 1195 >fan1_input && echo Main >fan1_label && chmod 666 fan1_min'
export PRIMARY_FACILITATOR_FAN_DIR=/tmp/fans
expect 0 'lab-host-b .*1195 .*1200 .*1200 .*1900' 'node-fan shows speed, floor, idle and maximum' make -s node-fan
grep -q 'lab-host-a: no fan this tool can drive' "$OUT" || fail "a machine without a controller was not named"
ok 'a machine without a fan controller is left to its firmware and named'
expect 0 'raise or restore' 'node-fan DRY_RUN changes nothing' make -s node-fan LEVEL=work DRY_RUN=1 NODE=lab-host-b
[ "$(docker exec primary-facilitator-test-b cat /tmp/fans/fan1_min)" = 1200 ] || fail "DRY_RUN moved the fan"
expect 0 'floor 1200 -> 1620 rpm' 'node-fan LEVEL=work raises the floor part of the way to the maximum' make -s node-fan LEVEL=work NODE=lab-host-b
expect 0 'floor 1620 -> 1900 rpm' 'node-fan LEVEL=100 goes to the maximum and no further' make -s node-fan LEVEL=100 NODE=lab-host-b
expect 0 'floor 1900 -> 1200 rpm' 'node-fan LEVEL=idle restores the floor the machine had' make -s node-fan LEVEL=idle NODE=lab-host-b
expect fail 'LEVEL is idle, work' 'node-fan refuses a level it does not know' make -s node-fan LEVEL=fast
unset PRIMARY_FACILITATOR_FAN_DIR
expect 0 'primary-facilitator-node.service' 'node-prepare DRY_RUN shows the unit and installs nothing' make -s node-prepare DRY_RUN=1 NODE=lab-host-b
grep -q 'echo performance' "$OUT" || fail "the governor is not in the planned unit"
expect 0 'governor left alone\|ExecStart=-/sbin/modprobe' 'node-prepare with an empty governor plans no governor change' make -s node-prepare DRY_RUN=1 NODE=lab-host-b NODE_CPU_GOVERNOR=
expect 0 'lab-host-a .*yes ' 'node-survey gathers what each machine is' make -s node-survey
[ -s "$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes/lab-host-a.facts" ] || fail "the survey was not kept on the primary"
ok 'the survey is kept on the primary, one file per machine'
printf 'lab-host-a 7000 13000 1000 8000\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/usage-nodes"
expect 0 'lab-host-a .* 6.0/7.0 ' 'cluster-usage puts what jobs reserved next to what the machine really does' env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/usage-nodes" make -s cluster-usage
grep -q '^(this-machine) ' "$OUT" || fail "the primary is not in the usage table"
ok 'the usage table includes this machine'
# A machine at 92 C whose sensors report no fan is named as such; one with a fan reading is only hot.
# The test host's own state shows in the row: a busy one adds "swapping", "overloaded" before it.
docker exec primary-facilitator-test-a sh -c 'mkdir -p /tmp/hwmon/hwmon0 && echo 92000 >/tmp/hwmon/hwmon0/temp1_input'
expect 0 'lab-host-a .* 92C  *-  *\([a-z]* \)*hot no-fan-reading' 'cluster-usage names a hot machine with no fan to read' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/usage-nodes" PRIMARY_FACILITATOR_HWMON_DIR=/tmp/hwmon PRIMARY_FACILITATOR_FAN_DIR=/tmp/no-fans PRIMARY_FACILITATOR_CPU_DIR=/tmp/no-cpu make -s cluster-usage NODE=lab-host-a
docker exec primary-facilitator-test-a sh -c 'echo 2400 >/tmp/hwmon/hwmon0/fan1_input'
expect 0 'lab-host-a .* 92C  *2400  *\([a-z]* \)*hot$' 'a fan any sensor chip reports is read when node-fan has none' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/usage-nodes" PRIMARY_FACILITATOR_HWMON_DIR=/tmp/hwmon PRIMARY_FACILITATOR_FAN_DIR=/tmp/no-fans PRIMARY_FACILITATOR_CPU_DIR=/tmp/no-cpu make -s cluster-usage NODE=lab-host-a
# A clock held down: by heat on a hot machine, for no reason that still holds on a cool one.
docker exec primary-facilitator-test-a sh -c 'mkdir -p /tmp/cpu/intel_pstate /tmp/cpu/cpu0/cpufreq && echo 50 >/tmp/cpu/intel_pstate/max_perf_pct && echo 3700000 | tee /tmp/cpu/cpu0/cpufreq/scaling_max_freq >/tmp/cpu/cpu0/cpufreq/cpuinfo_max_freq'
expect 0 'lab-host-a .* hot slowed-by-heat-to-50%' 'cluster-usage says a hot machine is slowed by its heat' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/usage-nodes" PRIMARY_FACILITATOR_HWMON_DIR=/tmp/hwmon PRIMARY_FACILITATOR_FAN_DIR=/tmp/no-fans PRIMARY_FACILITATOR_CPU_DIR=/tmp/cpu make -s cluster-usage NODE=lab-host-a
docker exec primary-facilitator-test-a sh -c 'echo 55000 >/tmp/hwmon/hwmon0/temp1_input; echo 100 >/tmp/cpu/intel_pstate/max_perf_pct; echo 1850000 >/tmp/cpu/cpu0/cpufreq/scaling_max_freq'
expect 0 'lab-host-a .* 55C .*clock-held-at-50%' 'and names a cool one whose clock is still held down' \
  env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/usage-nodes" PRIMARY_FACILITATOR_HWMON_DIR=/tmp/hwmon PRIMARY_FACILITATOR_FAN_DIR=/tmp/no-fans PRIMARY_FACILITATOR_CPU_DIR=/tmp/cpu make -s cluster-usage NODE=lab-host-a
docker exec primary-facilitator-test-a rm -rf /tmp/hwmon /tmp/cpu
expect 0 'read-only' 'cluster-usage DRY_RUN contacts nothing' make -s cluster-usage DRY_RUN=1
expect 0 'lab-host-b: sudo -n systemctl poweroff' 'node-poweroff DRY_RUN plans every cluster node' make -s node-poweroff DRY_RUN=1
expect 0 'lab-host-a: sudo -n systemctl reboot' 'node-reboot DRY_RUN plans a reboot' make -s node-reboot DRY_RUN=1 NODE=lab-host-a
expect 0 'kubectl drain lab-host-a' 'node-reboot drains the node before the machine goes down' make -s node-reboot DRY_RUN=1 NODE=lab-host-a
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
# A machine out of scheduling with no note of this tool was held back by hand: the report names
# the command that puts it back, and for the primary, which is no recorded machine, kubectl.
printf 'lab-host-b True off - test\nprimary True off - primary\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/cluster-state"
expect 0 'machines: 0 ready, 2 out of scheduling, 2 not joined' 'the machines report counts the primary when it is out of scheduling' \
  env PRIMARY_FACILITATOR_CLUSTER_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/cluster-state" scripts/cluster.sh machines
grep -q 'lab-host-b .*make node-resume NODE=lab-host-b' "$OUT" && grep -q 'primary .*primary-facilitator kubectl uncordon primary' "$OUT" ||
  fail "the machines report does not say how to put back a machine held by hand"
ok 'a machine held back by hand gets the command that puts it back, the primary included'
printf 'all %d checks passed\n' "$n"
