#!/usr/bin/env bash
# Record lab machines, enrol them over SSH with the fleet key, check them, forget them.
# Normally run through `make` (see `make help`). Design: docs/cluster-bootstrap.md
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# ---------------------------------------------------------------- node-add

cmd_node_add() {
  local name=${NAME:-} addr=${ADDR:-} user=${SSH_USER:-} role=${ROLE:-agent}
  local rcpu=${RESERVE_CPU:-$RESERVE_CPU_DEFAULT} rmem=${RESERVE_MEM:-$RESERVE_MEM_DEFAULT}
  [ -n "$name" ] && [ -n "$addr" ] && [ -n "$user" ] ||
    die "usage: make node-add NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent [ROLE=agent|ssh-only]"
  [[ $name =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "NAME must be lowercase letters, digits and '-': $name"
  [[ $addr =~ ^[A-Za-z0-9.:-]+$ ]] || die "ADDR is not an address or host name: $addr"
  [[ $user =~ ^[a-z_][a-z0-9_-]*$ ]] || die "SSH_USER is not a user name: $user"
  [[ $rcpu =~ ^[0-9]+m?$ ]] || die "RESERVE_CPU must look like 1 or 500m: $rcpu"
  [[ $rmem =~ ^[0-9]+(Mi|Gi)$ ]] || die "RESERVE_MEM must look like 2Gi or 512Mi: $rmem"
  case $role in agent | ssh-only) ;; *) die "ROLE must be agent or ssh-only: $role" ;; esac
  if [ -f "$CONF" ] && awk -v n="$name" -v a="$addr" \
    '$1 == "node" && ($2 == n || $3 == a) { found = 1 } END { exit !found }' "$CONF"; then
    die "a node with that name or address is already recorded in $CONF"
  fi
  if dry; then plan @local "append 'node $name $addr $user $role $rcpu $rmem' to $CONF and regenerate $SSH_CONFIG"; return; fi
  ensure_local
  say "node $name $addr $user $role $rcpu $rmem" >>"$CONF"
  write_ssh_config
  say "recorded $name ($user@$addr, $role) in $CONF. Next: make node-enroll"
}

cmd_node_list() {
  { say "NAME ADDRESS USER ROLE RESERVE_CPU RESERVE_MEM"; nodes_selected; } | awk '{ printf "%-14s %-16s %-12s %-9s %-12s %s\n", $1, $2, $3, $4, $5, $6 }'
}

# ---------------------------------------------------------------- node-enroll

PASSWORD=
PASSWORD_SET=0
need_password() {
  [ "$PASSWORD_SET" = 1 ] && return
  if [ -n "${PRIMARY_FACILITATOR_NODE_PASSWORD:-}" ]; then
    PASSWORD=$PRIMARY_FACILITATOR_NODE_PASSWORD
  else
    [ -r /dev/tty ] || die "no terminal to ask for the password on"
    printf 'Password of the user on the node(s) (not stored, not shown): ' >/dev/tty
    IFS= read -r -s PASSWORD </dev/tty
    printf '\n' >/dev/tty
  fi
  [ -n "$PASSWORD" ] || die "empty password"
  PASSWORD_SET=1
}

require_askpass_support() {
  local v
  v=$(ssh -V 2>&1 | sed -n 's/^OpenSSH_\([0-9]*\)\.\([0-9]*\).*/\1 \2/p')
  # shellcheck disable=SC2086
  set -- $v
  if [ $# -ne 2 ] || [ "$1" -lt 8 ] || { [ "$1" -eq 8 ] && [ "$2" -lt 4 ]; }; then
    die "OpenSSH 8.4 or newer is needed on this machine to answer the password prompt (found: $(ssh -V 2>&1))"
  fi
  command -v ssh-copy-id >/dev/null || die "ssh-copy-id not found"
}

# Installs one sudoers file for the invoking user; the password arrives on stdin for `sudo -S`.
sudo_rule_cmd() {
  cat <<EOS
sudo -S -p '' sh -c 't=\$(mktemp) && printf "%s ALL=(ALL) NOPASSWD:ALL\n" "\$SUDO_USER" >"\$t" && visudo -cf "\$t" >/dev/null && install -m 0440 -o 0 -g 0 "\$t" $SUDOERS; r=\$?; rm -f "\$t"; exit \$r'
EOS
}

cmd_node_enroll() {
  local sel name addr user role _c _m tmp helper log failed=0
  sel=$(nodes_selected)
  local sudo_rule
  sudo_rule=$(setting SUDO_RULE sudo_rule 0)

  ensure_key
  dry || write_ssh_config

  if dry; then
    while read -r name addr user role _c _m <&3; do
      plan @local "ssh-copy-id -i $KEY.pub $user@$addr   (password answered through SSH_ASKPASS; host key recorded in $KNOWN)"
      plan "$name" "true   (prove key-only login)"
      [ "$sudo_rule" = 1 ] && plan "$name" "$(sudo_rule_cmd)   (password on stdin)"
    done 3<<<"$sel"
    return
  fi

  require_askpass_support
  # ssh-copy-id keeps its scratch files under ~/.ssh and fails on a machine that has never used
  # SSH. Nothing of the operator's is read or written there; only the directory must exist.
  [ -d "$HOME/.ssh" ] || mkdir -m 700 "$HOME/.ssh"
  tmp=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  helper=$tmp/askpass
  log=$tmp/log
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nprintf "%%s\\n" "$PRIMARY_FACILITATOR_ASKPASS_VALUE"\n' >"$helper"
  chmod 700 "$helper"

  while read -r name addr user role _c _m <&3; do
    if node_ssh "$name" true </dev/null 2>/dev/null; then
      say "$name: key login already works"
    else
      need_password
      # ssh-copy-id treats any DRY_RUN in its environment as its own dry-run switch; the library
      # already stops exporting it, and this keeps the call safe on its own.
      if ! env -u DRY_RUN PRIMARY_FACILITATOR_ASKPASS_VALUE="$PASSWORD" SSH_ASKPASS="$helper" SSH_ASKPASS_REQUIRE=force \
        ssh-copy-id -i "$KEY.pub" -o UserKnownHostsFile="$KNOWN" -o StrictHostKeyChecking=accept-new \
        -o IdentitiesOnly=yes -o NumberOfPasswordPrompts=1 -o ConnectTimeout=10 \
        "$user@$addr" </dev/null >"$log" 2>&1; then
        warn "$name: could not install the key on $user@$addr:"
        sed 's/^/    /' "$log" >&2
        failed=1
        continue
      fi
      if ! node_ssh "$name" true </dev/null 2>"$log"; then
        warn "$name: key was copied but key-only login fails:"
        sed 's/^/    /' "$log" >&2
        failed=1
        continue
      fi
      say "$name: enrolled (host key $(ssh-keygen -l -F "$addr" -f "$KNOWN" 2>/dev/null | awk '/SHA256/ {print $3; exit}'))"
    fi

    if node_ssh "$name" 'sudo -n true' </dev/null 2>/dev/null; then
      say "$name: sudo without a password already works"
    elif [ "$sudo_rule" = 1 ]; then
      need_password
      if printf '%s\n' "$PASSWORD" | node_ssh "$name" "$(sudo_rule_cmd)" >"$log" 2>&1 &&
        node_ssh "$name" 'sudo -n true' </dev/null 2>>"$log"; then
        say "$name: installed $SUDOERS (passwordless sudo for $user; removed by node-forget)"
      else
        warn "$name: could not install the sudo rule:"
        sed 's/^/    /' "$log" >&2
        failed=1
      fi
    else
      say "$name: sudo still asks for a password, so cluster-join will refuse this node."
      say "    To let this tool install k3s there: make node-enroll NODE=$name SUDO_RULE=1"
      say "    (installs $SUDOERS: passwordless sudo for $user; removed by node-forget)"
    fi
  done 3<<<"$sel"
  [ "$failed" = 0 ] || die "some nodes were not enrolled; fix and re-run (it is safe to repeat)"
  say "Next: make node-check"
}

# ---------------------------------------------------------------- node-check

# Runs on the node under plain sh; must work on Linux and macOS. Prints key=value lines.
check_snippet() {
  cat <<'EOS'
os=$(uname -s | tr 'A-Z' 'a-z'); echo "os=$os"; echo "arch=$(uname -m)"
echo "cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo '?')"
if [ "$os" = linux ]; then
  echo "mem_gb=$(awk '/^MemTotal/ {printf "%.0f", $2/1048576}' /proc/meminfo)"
  if [ -f /sys/fs/cgroup/cgroup.controllers ]; then echo cgroup=v2; else echo cgroup=v1; fi
  echo "ports_busy=$( (ss -Hltnu 2>/dev/null || true) | awk '{n=split($5,a,":"); p=a[n]; if (p==6443||p==8472||p==10250) s=s p ","} END {print s}')"
  echo "addrs=$( (ip -o -4 addr show 2>/dev/null || true) | awk '{s=s $4 ","} END {print s}')"
else
  echo "mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 ))"; echo cgroup=-
fi
echo "disk_gb=$(df -Pk / | awk 'NR==2 {printf "%.0f", $4/1048576}')"
if sudo -n true 2>/dev/null; then echo sudo=yes; else echo sudo=no; fi
if command -v docker >/dev/null 2>&1; then echo docker=yes; else echo docker=no; fi
if command -v k3s >/dev/null 2>&1 || [ -e /etc/rancher/k3s ]; then
  if grep -qs 'managed by primary-facilitator' /etc/rancher/k3s/config.yaml; then echo k3s=ours; else echo k3s=foreign; fi
else echo k3s=none; fi
dev=$( (ip -o -4 route get 192.0.2.1 2>/dev/null || true) | sed -n 's/.* dev \([^ ]*\).*/\1/p')
[ -z "$dev" ] || echo "mac=$(cat "/sys/class/net/$dev/address" 2>/dev/null)"
echo "now=$(date +%s)"
EOS
}

cmd_node_check() {
  local sel name addr user role _c _m out out_hits verdict notes skew now bad=0
  sel=$(nodes_selected)
  if dry; then
    while read -r name addr user role _c _m <&3; do plan "$name" "sh -s   (read-only probe: OS, CPUs, memory, disk, sudo, ports, Docker, k3s, clock)"; done 3<<<"$sel"
    return
  fi
  [ -f "$SSH_CONFIG" ] || die "run make node-enroll first"
  get() { printf '%s\n' "$out" | sed -n "s/^$1=//p" | head -n 1; }
  printf '%-14s %-8s %-5s %-7s %-8s %4s %6s %7s %-6s %-6s %-7s %s\n' \
    NODE ROLE LOGIN OS ARCH CPU MEM_GB DISK_GB CGROUP DOCKER K3S VERDICT
  while read -r name addr user role _c _m <&3; do
    if ! out=$(check_snippet | node_ssh "$name" 'sh -s' 2>/dev/null); then
      printf '%-14s %-8s %-5s %s\n' "$name" "$role" no "not ready: key login to $user@$addr fails (make node-enroll)"
      bad=1
      continue
    fi
    # Remembered for node-wake, which has to find the machine while it is switched off.
    if [ -n "$(get mac)" ]; then mkdir -p "$STATE/nodes" && get mac >"$STATE/nodes/$name.mac"; fi
    verdict=ready notes=
    if [ "$role" = agent ]; then
      [ "$(get os)" = linux ] || { verdict='not ready'; notes="$notes k3s needs Linux (use ROLE=ssh-only);"; }
      [ "$(get sudo)" = yes ] || { verdict='not ready'; notes="$notes sudo asks for a password;"; }
      [ "$(get k3s)" != foreign ] || { verdict='not ready'; notes="$notes a k3s not installed by this tool is present;"; }
      if [ "$(get k3s)" = none ]; then
        [ -z "$(get ports_busy)" ] || { verdict='not ready'; notes="$notes ports in use: $(get ports_busy);"; }
        out_hits=$(cidr_hits "$(get addrs)")
        [ -z "$out_hits" ] || { verdict='not ready'; notes="$notes addresses inside the pod/service range: $out_hits(set CLUSTER_CIDR/SERVICE_CIDR);"; }
      fi
      [ "$(get cgroup)" != v1 ] || notes="$notes warning: cgroup v1;"
    fi
    now=$(date +%s)
    skew=$((now - $(get now)))
    [ "${skew#-}" -le 30 ] || notes="$notes warning: clock differs by ${skew#-}s;"
    [ "$verdict" = ready ] || bad=1
    printf '%-14s %-8s %-5s %-7s %-8s %4s %6s %7s %-6s %-6s %-7s %s\n' "$name" "$role" yes \
      "$(get os)" "$(get arch)" "$(get cpus)" "$(get mem_gb)" "$(get disk_gb)" "$(get cgroup)" \
      "$(get docker)" "$(get k3s)" "$verdict${notes:+:$notes}"
  done 3<<<"$sel"
  [ "$bad" = 0 ] || die "not every node is ready"
}

# ---------------------------------------------------------------- node-forget

cmd_node_forget() {
  need_node
  local sel name addr user _rest blob f
  sel=$(nodes_selected)
  read -r name addr user _rest <<<"$sel"
  blob=$(awk '{print $2}' "$KEY.pub" 2>/dev/null || true)
  if ! dry && node_ssh "$name" "grep -qs '$MARKER' $K3S_CONFIG" </dev/null 2>/dev/null; then
    die "$name is still set up as a cluster node; run make cluster-leave NODE=$name first"
  fi
  confirm "Remove this machine's access to $name ($user@$addr)?"
  if dry || node_ssh "$name" true </dev/null 2>/dev/null; then
    on "$name" "sudo -n rm -f $SUDOERS 2>/dev/null; f=\$HOME/.ssh/authorized_keys; if [ -f \"\$f\" ]; then grep -vF '$blob' \"\$f\" > \"\$f.primary-facilitator-tmp\" || true; cat \"\$f.primary-facilitator-tmp\" > \"\$f\"; rm -f \"\$f.primary-facilitator-tmp\"; fi" </dev/null
  else
    warn "$name is not reachable with the fleet key; removing the local record only"
  fi
  if dry; then plan @local "remove $name from $CONF, $KNOWN and $SSH_CONFIG"; return; fi
  awk -v n="$name" '!($1 == "node" && $2 == n)' "$CONF" >"$CONF.tmp" && cat "$CONF.tmp" >"$CONF" && rm -f "$CONF.tmp"
  [ ! -f "$KNOWN" ] || ssh-keygen -q -R "$addr" -f "$KNOWN" >/dev/null 2>&1 || true
  rm -f "$KNOWN.old"
  for f in mac facts fan benchmark; do rm -f "$STATE/nodes/$name.$f"; done
  write_ssh_config
  say "$name: forgotten"
}


# ---------------------------------------------------------------- node-reserve

# Change what one machine keeps back from test jobs; applied to the machine by cluster-join.
cmd_node_reserve() {
  local name addr user role oldc oldm rcpu rmem
  need_node
  read -r name addr user role oldc oldm <<<"$(nodes_selected)"
  rcpu=${RESERVE_CPU:-$oldc} rmem=${RESERVE_MEM:-$oldm}
  [ -n "${RESERVE_CPU:-}${RESERVE_MEM:-}" ] || die "usage: make node-reserve NODE=$name RESERVE_CPU=1 RESERVE_MEM=2Gi   (now: $oldc CPU, $oldm)"
  [[ $rcpu =~ ^[0-9]+m?$ ]] || die "RESERVE_CPU must look like 1 or 500m: $rcpu"
  [[ $rmem =~ ^[0-9]+(Mi|Gi)$ ]] || die "RESERVE_MEM must look like 2Gi or 512Mi: $rmem"
  if dry; then plan @local "set the reserve of $name in $CONF to $rcpu CPU, $rmem (was $oldc, $oldm)"; return; fi
  awk -v n="$name" -v l="node $name $addr $user $role $rcpu $rmem" '$1 == "node" && $2 == n { print l; next } { print }' "$CONF" >"$CONF.tmp" &&
    cat "$CONF.tmp" >"$CONF" && rm -f "$CONF.tmp"
  say "$name: reserve recorded as $rcpu CPU, $rmem (was $oldc, $oldm). To apply it on the machine: make cluster-join NODE=$name"
}

# ---------------------------------------------------------------- node-poweroff / node-reboot / node-resume

# The cluster nodes to act on: role agent only (the primary is never in the list), or NODE=.
power_targets() { nodes_selected | awk '$4 == "agent" { print $1 }'; }

# power ACTION WHY — cordon each target so nothing new lands on it, drain it (a run still on it,
# when FORCE=1 allows that, is evicted and started again by its job; a machine that goes down under
# it kills the run with exit 255, which reads as a failure of the code: met), then ask it to power
# off or reboot a second later (so the SSH command returns cleanly).
power() {
  local action=$1 targets name
  targets=$(power_targets)
  [ -n "$targets" ] || die "no cluster node selected"
  if dry; then
    for name in $targets; do
      plan @local "kubectl cordon $name; kubectl annotate node $name $POWER_NOTE=$action; kubectl drain $name --ignore-daemonsets --delete-emptydir-data"
      plan "$name" "sudo -n systemctl $action"
    done
    return 0
  fi
  refuse_running_runs "$targets"
  confirm "$(printf '%s' "$action" | sed 's/poweroff/Power off/; s/reboot/Reboot/') $(printf '%s' "$targets" | tr '\n' ' ')? The primary is not touched."
  for name in $targets; do
    if ! node_ssh "$name" true </dev/null 2>/dev/null; then say "$name: not reachable (already off?)"; continue; fi
    if have_cluster && kc get "node/$name" >/dev/null 2>&1; then
      kc cordon "$name" >/dev/null
      kc annotate --overwrite "node/$name" "$POWER_NOTE=$action" \
        "$POWER_BOOT=$(kc get "node/$name" -o jsonpath='{.status.nodeInfo.bootID}' 2>/dev/null)" >/dev/null
      kc drain "$name" --ignore-daemonsets --delete-emptydir-data --timeout=120s >/dev/null 2>&1 ||
        warn "$name: not drained within 2 minutes; what still runs on it ends with the machine"
    fi
    BOOT_IDS="$BOOT_IDS$name=$(node_ssh "$name" 'cat /proc/sys/kernel/random/boot_id' </dev/null 2>/dev/null) "
    node_ssh "$name" "sudo -n sh -c '(sleep 1; systemctl $action) >/dev/null 2>&1 &'" </dev/null
    say "$name: $action requested"
  done
}

cmd_node_poweroff() {
  BOOT_IDS=''
  power poweroff
  dry || say "To switch them on: make node-wake, or by hand; one switched on by hand is back in scheduling at the next run (auto_resume), or at once with make node-resume"
}

# resume_one NAME — once the node is Ready again, let the scheduler use it.
resume_one() {
  local name=$1 i=0
  have_cluster && kc get "node/$name" >/dev/null 2>&1 || return 0
  until kc wait --for=condition=Ready "node/$name" --timeout=10s >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -lt 30 ] || { warn "$name: not Ready in the cluster yet; run make node-resume later"; return 1; }
  done
  kc uncordon "$name" >/dev/null
  kc annotate "node/$name" "$POWER_NOTE-" "$POWER_BOOT-" >/dev/null
  say "$name: Ready and schedulable"
}

cmd_node_reboot() {
  local name before now i failed=0
  BOOT_IDS=''
  power reboot
  dry && return
  for name in $(power_targets); do
    before=$(printf '%s' "$BOOT_IDS" | tr ' ' '\n' | sed -n "s/^$name=//p")
    [ -n "$before" ] || continue
    i=0
    until now=$(node_ssh "$name" 'cat /proc/sys/kernel/random/boot_id' </dev/null 2>/dev/null) && [ -n "$now" ] && [ "$now" != "$before" ]; do
      i=$((i + 1))
      if [ "$i" -ge 60 ]; then warn "$name: did not come back within 5 minutes"; failed=1; continue 2; fi
      sleep 5
    done
    say "$name: back up"
    resume_one "$name" || failed=1
  done
  [ "$failed" = 0 ] || die "not every machine came back; see above"
}

# Switch machines on with a wake-on-LAN packet, wait until they answer, and put them back into
# scheduling. Needs the hardware address node-check recorded while the machine was on, and
# wake-on-LAN enabled in the machine's firmware.
cmd_node_wake() {
  local name addr mac i failed=0 broadcast
  for name in $(power_targets); do
    addr=$(nodes_selected | awk -v n="$name" '$1 == n { print $2 }')
    mac=$(cat "$STATE/nodes/$name.mac" 2>/dev/null || true)
    if [ -z "$mac" ]; then
      warn "$name: no hardware address recorded; run make node-check while it is switched on"
      failed=1
      continue
    fi
    broadcast=$(printf '%s' "$addr" | sed -n 's/^\([0-9]*\.[0-9]*\.[0-9]*\)\.[0-9]*$/\1.255/p')
    if dry; then plan @local "scripts/wake.py $mac $broadcast   (wake $name), then wait for it and resume it"; continue; fi
    if node_ssh "$name" true </dev/null 2>/dev/null; then say "$name: already on"
    else
      "$ROOT/scripts/wake.py" "$mac" $broadcast
      say "$name: wake packet sent to $mac"
    fi
  done
  dry && return
  for name in $(power_targets); do
    [ -f "$STATE/nodes/$name.mac" ] || continue
    i=0
    until node_ssh "$name" true </dev/null 2>/dev/null; do
      i=$((i + 1))
      if [ "$i" -ge 36 ]; then
        warn "$name: did not answer within 3 minutes. Is wake-on-LAN enabled in its firmware? Switch it on by hand, then make node-resume"
        failed=1
        continue 2
      fi
      sleep 5
    done
    say "$name: up"
    resume_one "$name" || failed=1
  done
  [ "$failed" = 0 ] || die "not every machine came up; see above"
}

# Machines this tool took out of scheduling (node-poweroff, or a reboot that was not waited out).
# One held back by hand carries no note. It is put back only when it is named (NODE=…): a bare
# node-resume leaves it out and says which command puts it back (met: three nodes cordoned by
# hand before an upgrade of the primary, and a node-resume that found nothing to do).
cmd_node_resume() {
  local name note failed=0 any=0 held=''
  have_cluster || die "no cluster to resume nodes in"
  local ready targets
  targets=$(power_targets)
  # Machines that are already up first: one that is still off must not keep the others waiting.
  if ! dry; then
    ready=$(kc get nodes --no-headers 2>/dev/null | awk '$2 ~ /^Ready/ { print $1 }')
    targets=$( { printf '%s\n' $targets | grep -xF "$ready" || true; printf '%s\n' $targets | grep -vxF "$ready" || true; } )
  fi
  for name in $targets; do
    note=$(kc get "node/$name" -o jsonpath="{.metadata.annotations.primary-facilitator/power}" 2>/dev/null || true)
    if [ -z "$note" ]; then
      [ "$(kc get "node/$name" -o jsonpath="{.spec.unschedulable}" 2>/dev/null || true)" = true ] || continue
      if [ -z "$NODE" ]; then held="$held $name"; continue; fi
    fi
    any=1
    if dry; then plan @local "wait for node/$name to be Ready; kubectl uncordon $name"; continue; fi
    resume_one "$name" || failed=1
  done
  for name in $held; do
    say "$name: out of scheduling, and not by this tool (held back by hand): make node-resume NODE=$name puts it back"
  done
  [ "$any" = 1 ] || [ -n "$held" ] || say "no machine is waiting to be resumed"
  [ "$failed" = 0 ] || die "some machines are not Ready yet (still booting, or still off)"
}

# ---------------------------------------------------------------- node-benchmark

# Runs on the node under plain sh. Prints key=value lines. Short on purpose (about a minute):
# the numbers rank machines against each other, they are not a study of one machine.
BENCHMARK='
missing=""
for c in sysbench fio; do command -v $c >/dev/null 2>&1 || missing="$missing $c"; done
if [ -n "$missing" ]; then echo "missing=$missing"; exit 0; fi
n=$(nproc)
echo "cpus=$n"
echo "load=$(cut -d" " -f1 /proc/loadavg)"
echo "swap_used_mb=$(awk "/SwapTotal/ {t=\$2} /SwapFree/ {f=\$2} END {printf \"%d\", (t-f)/1024}" /proc/meminfo)"
echo "mem_gb=$(awk "/MemTotal/ {printf \"%d\", \$2/1048576}" /proc/meminfo)"
# One core: the best of three short runs, each held on a different core. A single run lands
# wherever the scheduler puts it, and one busy core then halves the result.
best=0
for c in 1 $((n / 3)) $((n * 2 / 3)); do
  if command -v taskset >/dev/null 2>&1; then v=$(taskset -c $c sysbench cpu --threads=1 --time=3 run 2>/dev/null | awk "/events per second/ {printf \"%d\", \$4}")
  else v=$(sysbench cpu --threads=1 --time=3 run 2>/dev/null | awk "/events per second/ {printf \"%d\", \$4}"); fi
  [ "${v:-0}" -gt "$best" ] && best=$v
done
echo "cpu_single=$best"
echo "cpu_all=$(sysbench cpu --threads=$n --time=8 run 2>/dev/null | awk "/events per second/ {printf \"%d\", \$4}")"
echo "memory_mib_s=$(sysbench memory --threads=1 --memory-block-size=1M --memory-total-size=100G --time=5 run 2>/dev/null | awk "/MiB\/sec/ {gsub(/[()]/, \"\"); printf \"%d\", \$(NF-1)}")"
# Disk: where k3s keeps its data when that can be written, else /var/tmp. One small file,
# removed afterwards whatever happens.
d=$(mktemp -d /var/tmp/primary-facilitator-benchmark.XXXXXX) || exit 0
trap "rm -rf $d" EXIT INT TERM
echo "disk_sync_write_iops=$(fio --name=w --directory=$d --rw=randwrite --bs=4k --size=128M --fsync=1 --runtime=12 --time_based --minimal 2>/dev/null | awk -F";" "{printf \"%d\", \$49}")"
echo "disk_read_iops=$(fio --name=r --directory=$d --rw=randread --bs=4k --size=128M --direct=1 --runtime=8 --time_based --minimal 2>/dev/null | awk -F";" "{printf \"%d\", \$8}")"
command -v iperf3 >/dev/null 2>&1 && echo "iperf3=yes"
'

# bench_get FILE KEY
bench_get() { [ -f "$1" ] && sed -n "s/^$2=//p" "$1" | head -n 1; }

# benchmark_table — the recorded results, fastest single core = 100.
benchmark_table() {
  local f name any=0
  for f in "$STATE"/nodes/*.benchmark; do [ -f "$f" ] && any=1; done
  [ "$any" = 1 ] || { say "no machine has been benchmarked yet: make node-benchmark"; return; }
  printf '%-12s %4s %6s %8s %8s %6s %10s %10s %9s %-10s %s\n' NODE CPUS MEM_GB CPU_1 CPU_ALL REL_1 MEM_MiB/s SYNC_IOPS READ_IOPS NET_Mbit/s MEASURED
  local best
  best=$(for f in "$STATE"/nodes/*.benchmark; do bench_get "$f" cpu_single; done | sort -n | tail -n 1)
  for f in "$STATE"/nodes/*.benchmark; do
    [ -f "$f" ] || continue
    name=$(basename "$f" .benchmark)
    printf '%-12s %4s %6s %8s %8s %6s %10s %10s %9s %-10s %s%s\n' "$name" "$(bench_get "$f" cpus)" "$(bench_get "$f" mem_gb)" \
      "$(bench_get "$f" cpu_single)" "$(bench_get "$f" cpu_all)" "$(( $(bench_get "$f" cpu_single) * 100 / ${best:-1} ))" \
      "$(bench_get "$f" memory_mib_s)" "$(bench_get "$f" disk_sync_write_iops)" "$(bench_get "$f" disk_read_iops)" \
      "$(v=$(bench_get "$f" net_mbit); printf '%s' "${v:--}")" "$(bench_get "$f" measured)" \
      "$([ "$(bench_get "$f" busy)" = 1 ] && printf '  (machine was busy: load %s, %s MB in swap)' "$(bench_get "$f" load)" "$(bench_get "$f" swap_used_mb)")"
  done
}

cmd_node_benchmark() {
  local sel name addr _u role _rest out file missing failed=0 net cpus load
  if [ "${SHOW:-0}" = 1 ]; then benchmark_table; return; fi
  sel=$(nodes_selected)
  while read -r name addr _u role _rest <&3; do
    if dry; then plan "$name" "sysbench cpu (1 thread, all threads), sysbench memory, fio on a 128 MB file under /var/tmp (removed), iperf3 to this machine; about a minute; record in $STATE/nodes/$name.benchmark"; continue; fi
    say "$name: measuring (about a minute)…"
    if ! out=$(node_ssh "$name" "$BENCHMARK" </dev/null 2>/dev/null); then warn "$name: cannot be reached"; failed=1; continue; fi
    missing=$(printf '%s\n' "$out" | sed -n 's/^missing= *//p')
    if [ -n "$missing" ]; then
      warn "$name: not installed there: $missing. On that machine: sudo apt install -y sysbench fio iperf3"
      failed=1; continue
    fi
    # Network: the node serves once, this machine sends for a few seconds. Skipped quietly when
    # either side has no iperf3 or the port is closed.
    net=''
    if have iperf3 && printf '%s\n' "$out" | grep -x 'iperf3=yes' >/dev/null; then
      node_ssh "$name" 'iperf3 -s -1 -D >/dev/null 2>&1' </dev/null || true
      sleep 1
      net=$(iperf3 -c "$addr" -t 4 -J 2>/dev/null | python3 -c 'import json, sys
try: print(int(json.load(sys.stdin)["end"]["sum_received"]["bits_per_second"] / 1e6))
except Exception: pass' || true)
    fi
    cpus=$(printf '%s\n' "$out" | sed -n 's/^cpus=//p') load=$(printf '%s\n' "$out" | sed -n 's/^load=//p')
    file=$STATE/nodes/$name.benchmark
    mkdir -p "$STATE/nodes"
    {
      printf '%s\n' "$out" | grep -v '^iperf3='
      [ -z "$net" ] || say "net_mbit=$net"
      say "measured=$(date +%Y-%m-%d)"
      # Busy: more than a quarter of the cores were already in use, or the machine was swapping.
      awk -v l="$load" -v c="$cpus" -v s="$(printf '%s\n' "$out" | sed -n 's/^swap_used_mb=//p')" 'BEGIN { print "busy=" ((l > c / 4 || s > 512) ? 1 : 0) }'
    } >"$file"
    [ "$(bench_get "$file" busy)" != 1 ] || warn "$name: was busy while measured (load $load, $(bench_get "$file" swap_used_mb) MB in swap); the numbers undersell it. Measure again when it is idle"
    [ -n "$net" ] || say "$name: network not measured (iperf3 is needed on both this machine and the node, port 5201 open)"
  done 3<<<"$sel"
  dry && return
  say
  benchmark_table
  [ "$failed" = 0 ] || die "not every machine was measured"
}

# ---------------------------------------------------------------- node-fan

# Where a machine's fan controller shows its fans. Today: Apple's controller (the applesmc
# driver), which lets the lowest speed be raised while its firmware keeps deciding everything
# above that. PRIMARY_FACILITATOR_FAN_DIR replaces the directory, for tests.
FAN_DIR=${PRIMARY_FACILITATOR_FAN_DIR:-/sys/devices/platform/applesmc.768}

# fan_read NODE — one line per fan: number label rpm floor max
fan_read() {
  node_ssh "$1" "d=$FAN_DIR; for f in \$d/fan*_min; do [ -r \"\$f\" ] || continue; n=\${f##*/fan}; n=\${n%_min}; echo \"\$n \$(cat \$d/fan\${n}_label 2>/dev/null | tr -d ' ' || true) \$(cat \$d/fan\${n}_input) \$(cat \$f) \$(cat \$d/fan\${n}_max)\"; done; echo \"temp \$(cat /sys/class/hwmon/hwmon*/temp*_input 2>/dev/null | sort -n | tail -n 1)\"" </dev/null 2>/dev/null
}

# The floor a fan had before this tool first raised it is kept, so "idle" can put it back.
fan_idle_floor() { # NODE FAN CURRENT
  local file=$STATE/nodes/$1.fan have
  have=$(sed -n "s/^fan$2=//p" "$file" 2>/dev/null | head -n 1)
  if [ -z "$have" ]; then mkdir -p "$STATE/nodes"; say "fan$2=$3" >>"$file"; have=$3; fi
  printf '%s' "$have"
}

cmd_node_fan() {
  local sel name _a _u _role _rest out fan label rpm floor max idle want level=${LEVEL:-} percent any temp
  case $level in '' | idle | work) ;; *) [[ $level =~ ^[0-9]+$ ]] && [ "$level" -le 100 ] || die "LEVEL is idle, work, or a number from 0 to 100 (per cent of the way from the idle speed to the fan's maximum)" ;; esac
  percent=$level
  [ "$level" != work ] || percent=$(setting FAN_WORK_PERCENT fan_work_percent 60)
  [ "$level" != idle ] || percent=0
  [ -z "$percent" ] || [[ $percent =~ ^[0-9]+$ ]] && [ "${percent:-0}" -le 100 ] || die "fan_work_percent must be a number from 0 to 100"
  sel=$(nodes_selected)
  [ -n "$level" ] || printf '%-12s %-4s %-10s %6s %6s %6s %6s %s\n' NODE FAN LABEL RPM FLOOR IDLE MAX HOTTEST
  while read -r name _a _u _role _rest <&3; do
    if dry; then
      if [ -n "$level" ]; then plan "$name" "raise or restore the lowest fan speed under $FAN_DIR to $percent% of the way from idle to maximum (the firmware keeps control above it)"
      else plan "$name" "read-only: fan speeds under $FAN_DIR and the hottest sensor"; fi
      continue
    fi
    if ! out=$(fan_read "$name"); then [ "${QUIET:-0}" = 1 ] || warn "$name: cannot be reached"; continue; fi
    temp=$(printf '%s\n' "$out" | awk '$1 == "temp" && $2 != "" { printf "%d C", $2 / 1000 }')
    any=0
    while read -r fan label rpm floor max; do
      [ "$fan" != temp ] && [ -n "$max" ] || continue
      any=1
      idle=$(fan_idle_floor "$name" "$fan" "$floor")
      if [ -z "$level" ]; then
        printf '%-12s %-4s %-10s %6s %6s %6s %6s %s\n' "$name" "$fan" "${label:--}" "$rpm" "$floor" "$idle" "$max" "$temp"
        continue
      fi
      # Never below what the machine had, never above what the fan can do.
      want=$((idle + (max - idle) * percent / 100))
      [ "$want" -ge "$idle" ] || want=$idle
      [ "$want" -le "$max" ] || want=$max
      if [ "$want" = "$floor" ]; then [ "${QUIET:-0}" = 1 ] || say "$name: fan $fan already at a floor of $floor rpm"; continue; fi
      if node_ssh "$name" "echo $want | sudo -n tee $FAN_DIR/fan${fan}_min >/dev/null" </dev/null 2>/dev/null; then
        [ "${QUIET:-0}" = 1 ] || say "$name: fan $fan floor $floor -> $want rpm (idle $idle, maximum $max; hottest sensor $temp)"
      else warn "$name: could not set the fan (sudo without a password is needed there: make node-enroll SUDO_RULE=1)"; fi
    done <<<"$out"
    [ "$any" = 1 ] || [ "${QUIET:-0}" = 1 ] || say "$name: no fan this tool can drive (hottest sensor ${temp:-unknown}); its own firmware stays in charge"
  done 3<<<"$sel"
}

# ---------------------------------------------------------------- node-prepare, node-survey

TUNING_UNIT=/etc/systemd/system/primary-facilitator-node.service

# What node-prepare leaves on a machine: the measuring tools, and one unit that at every start
# loads the fan controller's driver where there is one and sets the processor governor.
tuning_unit() {
  local governor=$1
  cat <<UNIT
# $MARKER — written by make node-prepare; removed by make node-prepare UNDO=1
[Unit]
Description=primary-facilitator: fan driver and processor governor for cluster work

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=-/sbin/modprobe applesmc
$([ -z "$governor" ] || printf "ExecStart=/bin/sh -c 'for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do [ -w \$f ] && echo %s > \$f; done; true'" "$governor")

[Install]
WantedBy=multi-user.target
UNIT
}

cmd_node_prepare() {
  local sel name _a _u _role _rest tools governor have failed=0
  tools=$(setting NODE_TOOLS node_tools 'sysbench fio iperf3 lm-sensors')
  governor=$(setting NODE_CPU_GOVERNOR node_cpu_governor performance)
  [[ $governor =~ ^[a-z]*$ ]] || die "node_cpu_governor must be a governor's name, or empty to leave it alone"
  sel=$(nodes_selected)
  while read -r name _a _u _role _rest <&3; do
    if [ "${UNDO:-0}" = 1 ]; then
      on "$name" "if grep -qs '$MARKER' $TUNING_UNIT; then sudo -n systemctl disable --now primary-facilitator-node.service; sudo -n rm -f $TUNING_UNIT; sudo -n systemctl daemon-reload; echo removed; else echo 'nothing of this tool to remove'; fi" </dev/null || failed=1
      dry || say "$name: the unit is gone; the governor returns to the machine's default at its next start. Installed packages are left"
      continue
    fi
    if ! dry; then
      if ! node_ssh "$name" 'sudo -n true' </dev/null 2>/dev/null; then warn "$name: cannot be reached, or sudo asks for a password there (make node-enroll SUDO_RULE=1)"; failed=1; continue; fi
      have=$(node_ssh "$name" "cat $TUNING_UNIT 2>/dev/null || true" </dev/null)
      if [ -n "$have" ] && ! printf '%s' "$have" | grep "$MARKER" >/dev/null; then warn "$name: $TUNING_UNIT exists and was not written by this tool; not touching it"; failed=1; continue; fi
    fi
    [ -z "$tools" ] || on "$name" "missing=''; for p in $tools; do dpkg -s \$p >/dev/null 2>&1 || missing=\"\$missing \$p\"; done; if [ -n \"\$missing\" ]; then sudo -n env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get install -y -qq \$missing >/dev/null 2>&1 && echo \"installed:\$missing\"; else echo 'tools already installed'; fi" </dev/null || { warn "$name: the tools could not be installed"; failed=1; }
    tuning_unit "$governor" | put "$name" "$TUNING_UNIT" 0644
    on "$name" "sudo -n systemctl daemon-reload && sudo -n systemctl enable -q primary-facilitator-node.service && sudo -n systemctl restart primary-facilitator-node.service" </dev/null || failed=1
    dry || say "$name: prepared (governor: ${governor:-left alone}; now $(node_ssh "$name" 'cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown' </dev/null))"
  done 3<<<"$sel"
  [ "$failed" = 0 ] || die "not every machine was prepared"
}

# Runs on the node under plain sh; prints key=value lines. Read-only.
SURVEY='
echo "model=$(cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null | tr "\n" " " | sed "s/ *$//")"
echo "cpu=$(sed -n "s/^model name[^:]*: *//p" /proc/cpuinfo | head -n 1)"
echo "cpus=$(nproc)"
echo "mem_gb=$(awk "/MemTotal/ {printf \"%d\", \$2/1048576}" /proc/meminfo)"
echo "swap_used_mb=$(awk "/SwapTotal/ {t=\$2} /SwapFree/ {f=\$2} END {printf \"%d\", (t-f)/1024}" /proc/meminfo)"
echo "load=$(cut -d" " -f1 /proc/loadavg)"
echo "governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)"
r=$(df --output=source / 2>/dev/null | tail -n 1); b=$(lsblk -no pkname "$r" 2>/dev/null | head -n 1); [ -n "$b" ] || b=$(basename "$r")
echo "disk=$( [ "$(cat /sys/block/$b/queue/rotational 2>/dev/null)" = 1 ] && echo spinning || echo solid-state)"
echo "disk_free_gb=$(df -BG --output=avail / | tail -n 1 | tr -dc 0-9)"
echo "hottest_c=$(cat /sys/class/hwmon/hwmon*/temp*_input 2>/dev/null | sort -n | tail -n 1 | awk "{printf \"%d\", \$1/1000}")"
echo "fans=$(ls FAN_DIR/fan*_min 2>/dev/null | wc -l)"
echo "containers=$(docker ps -q 2>/dev/null | wc -l)"
t=""; for c in sysbench fio iperf3 sensors; do command -v $c >/dev/null 2>&1 && t="$t$c,"; done; echo "tools=${t%,}"
echo "prepared=$(grep -qs "managed by primary-facilitator" /etc/systemd/system/primary-facilitator-node.service && echo yes || echo no)"
'

# One table of what every machine is, gathered here on the primary and kept per machine.
cmd_node_survey() {
  local sel name _a _u _role _rest out file f
  if dry; then plan @nodes "read-only: model, processor, memory, governor, disk, sensors, fans, tools; recorded under $STATE/nodes/"; return; fi
  sel=$(nodes_selected)
  mkdir -p "$STATE/nodes"
  while read -r name _a _u _role _rest <&3; do
    file=$STATE/nodes/$name.facts
    if out=$(node_ssh "$name" "${SURVEY//FAN_DIR/$FAN_DIR}" </dev/null 2>/dev/null); then
      { printf '%s\n' "$out"; say "surveyed=$(date +%Y-%m-%d)"; say "reachable=yes"; } >"$file"
    elif [ -f "$file" ]; then sed -i.bak 's/^reachable=.*/reachable=no/' "$file" && rm -f "$file.bak"
    else say "reachable=no" >"$file"; fi
  done 3<<<"$sel"
  printf '%-10s %-5s %-24s %-34s %4s %4s %-12s %-11s %5s %4s %4s %-5s %-9s %s\n' NODE UP MODEL PROCESSOR CPUS MEM GOVERNOR DISK FREE HOT FANS CORE1 PREPARED TOOLS
  while read -r name _rest <&3; do
    f=$STATE/nodes/$name.facts
    printf '%-10s %-5s %-24.24s %-34.34s %4s %4s %-12s %-11s %4sG %3sC %4s %-5s %-9s %s\n' "$name" "$(bench_get "$f" reachable)" \
      "$(bench_get "$f" model)" "$(bench_get "$f" cpu)" "$(bench_get "$f" cpus)" "$(bench_get "$f" mem_gb)" "$(bench_get "$f" governor)" \
      "$(bench_get "$f" disk)" "$(bench_get "$f" disk_free_gb)" "$(bench_get "$f" hottest_c)" "$(bench_get "$f" fans)" \
      "$(v=$(bench_get "$STATE/nodes/$name.benchmark" cpu_single); printf '%s' "${v:--}")" "$(bench_get "$f" prepared)" "$(bench_get "$f" tools)"
  done 3<<<"$sel"
  say
  say "kept per machine in $STATE/nodes/<name>.facts; speed: make node-benchmark; fans: make node-fan"
}

case ${1:-} in
  add) cmd_node_add ;;
  benchmark) cmd_node_benchmark ;;
  fan) cmd_node_fan ;;
  enroll) cmd_node_enroll ;;
  check) cmd_node_check ;;
  list) cmd_node_list ;;
  forget) cmd_node_forget ;;
  poweroff) cmd_node_poweroff ;;
  prepare) cmd_node_prepare ;;
  survey) cmd_node_survey ;;
  reboot) cmd_node_reboot ;;
  resume) cmd_node_resume ;;
  returned) resume_returned ;;  # asked by primary-facilitator discover when no node is ready
  reserve) cmd_node_reserve ;;
  wake) cmd_node_wake ;;
  *) die "usage: $0 add|benchmark|enroll|fan|check|list|forget|poweroff|prepare|reboot|reserve|resume|survey|wake" ;;
esac
