#!/usr/bin/env bash
# Install, join, inspect and remove the k3s test cluster on enrolled machines.
# Normally run through `make` (see `make help`). Design: docs/cluster-bootstrap.md
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/project.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/project.sh"

# ---------------------------------------------------------------- k3s

install_env() {
  local K3S_VERSION K3S_CHANNEL
  K3S_VERSION=$(setting K3S_VERSION k3s_version "")
  # Running cluster-init again must not move a working cluster to whatever the channel now
  # points at: the agents are pinned to the version recorded the first time.
  [ -n "$K3S_VERSION" ] || K3S_VERSION=$(cat "$STATE/k3s-version" 2>/dev/null || true)
  K3S_CHANNEL=$(setting K3S_CHANNEL k3s_channel stable)
  if [ -n "$K3S_VERSION" ]; then
    [[ $K3S_VERSION =~ ^v[0-9][0-9A-Za-z.+-]*$ ]] || die "K3S_VERSION must look like v1.33.1+k3s1: $K3S_VERSION"
    printf "INSTALL_K3S_VERSION='%s'" "$K3S_VERSION"
  else
    [[ $K3S_CHANNEL =~ ^[A-Za-z0-9.-]+$ ]] || die "bad K3S_CHANNEL"
    printf "INSTALL_K3S_CHANNEL='%s'" "$K3S_CHANNEL"
  fi
}

INSTALLER_URL=${K3S_INSTALLER_URL:-https://get.k3s.io}

fetch_installer() {
  if [ -s "$INSTALLER" ]; then return; fi
  if dry; then plan @local "curl -sfL $INSTALLER_URL -o $INSTALLER"; return; fi
  ensure_local
  curl -sfL "$INSTALLER_URL" -o "$INSTALLER.tmp" || die "could not download the k3s installer from $INSTALLER_URL"
  head -n 1 "$INSTALLER.tmp" | grep '^#!/bin/sh' >/dev/null || die "downloaded installer does not look like a shell script"
  mv "$INSTALLER.tmp" "$INSTALLER"
  say "cached the k3s installer at $INSTALLER (delete it to fetch a newer one)"
}

refuse_foreign_k3s() { # NODE
  if run_at "$1" "{ command -v k3s >/dev/null 2>&1 || [ -e /etc/rancher/k3s ]; } && ! grep -qs '$MARKER' $K3S_CONFIG" </dev/null 2>/dev/null; then
    die "$1: a k3s that this tool did not install is present; not touching it"
  fi
}

# kubeconfig_copy ADDRESS — this tool's own copy of the cluster's credentials. They last a year.
kubeconfig_copy() {
  (umask 077 && sudo -n cat /etc/rancher/k3s/k3s.yaml | sed "s#https://127.0.0.1:6443#https://$1:6443#" >"$KUBECONFIG_FILE.new") &&
    [ -s "$KUBECONFIG_FILE.new" ] && mv -f "$KUBECONFIG_FILE.new" "$KUBECONFIG_FILE" || die "could not copy /etc/rancher/k3s/k3s.yaml"
}

cmd_cluster_init() {
  local primary first cluster_cidr service_cidr schedulable min_free reserve_cpus reserve_mem node
  min_free=$(setting PRIMARY_MIN_FREE_DISK primary_min_free_disk 5Gi)
  [[ $min_free =~ ^[0-9]+(Mi|Gi)$ ]] || die "primary_min_free_disk must look like 5Gi: $min_free"
  reserve_cpus=$(setting PRIMARY_RESERVE_CPUS primary_reserve_cpus 2)
  reserve_mem=$(setting PRIMARY_RESERVE_MEMORY primary_reserve_memory 4Gi)
  [[ $reserve_cpus =~ ^[0-9]+(\.[0-9]+)?$|^[0-9]+m$ ]] || die "primary_reserve_cpus must look like 2, 1.5 or 500m: $reserve_cpus"
  [[ $reserve_mem =~ ^[0-9]+(Mi|Gi)$ ]] || die "primary_reserve_memory must look like 4Gi: $reserve_mem"
  primary=$(setting PRIMARY_ADDR primary_addr "")
  cluster_cidr=$(setting CLUSTER_CIDR cluster_cidr "")
  service_cidr=$(setting SERVICE_CIDR service_cidr "")
  schedulable=$(setting PRIMARY_SCHEDULABLE primary_schedulable 0)
  case $schedulable in 0 | 1) ;; *) die "primary_schedulable must be 0 or 1: $schedulable" ;; esac
  [ "$(uname -s)" = Linux ] || die "the k3s server runs on Linux; this machine is $(uname -s)"
  if [ -z "$primary" ] && [ -f "$CONF" ]; then
    first=$(awk '$1 == "node" { print $3; exit }' "$CONF")
    [ -z "$first" ] || primary=$(ip -4 route get "$first" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
  fi
  [[ $primary =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    die "could not work out this machine's LAN address; set primary_addr in $CONF or pass PRIMARY_ADDR="
  local env was_installed=0
  env=$(install_env)
  ! grep -qs "$MARKER" "$K3S_CONFIG" || was_installed=1
  if ! dry; then
    refuse_foreign_k3s @local
    say "sudo is needed on this machine to install the k3s server"
    sudo -v
    ensure_local
  fi
  fetch_installer
  {
    say "# $MARKER — rewritten by make cluster-init"
    say "node-ip: $primary"
    say "advertise-address: $primary"
    say "tls-san: [\"$primary\"]"
    say "disable: [traefik, servicelb]"
    say "write-kubeconfig-mode: \"0600\""
    say "node-label: [\"$LABEL/role=primary\"]"
    [ "$schedulable" = 1 ] || say "node-taint: [\"CriticalAddonsOnly=true:NoExecute\"]"
    # k3s tells the kubelet to evict pods below 5% free disk, and then not to stop until 10%
    # more has been reclaimed: pressure that starts at 5% clears only at 15%. On a workstation
    # with a large, well-used disk that is over a hundred GB still free, and it keeps the
    # registry down. An absolute floor instead, with a small margin to clear it.
    say "kubelet-arg:"
    say "  - \"eviction-hard=nodefs.available<$min_free,imagefs.available<$min_free,nodefs.inodesFree<5%,memory.available<100Mi\""
    say "  - \"eviction-minimum-reclaim=nodefs.available=1Gi,imagefs.available=1Gi\""
    # Taking tests, the primary keeps a share for the cluster itself (its control plane, the
    # registry, the followers of runs) that no job is offered: the node's allocatable is what is
    # left, for the scheduler and for the sizes a run is given alike.
    [ "$schedulable" != 1 ] || say "  - \"system-reserved=cpu=$reserve_cpus,memory=$reserve_mem\""
    [ -z "$cluster_cidr" ] || say "cluster-cidr: $cluster_cidr"
    [ -z "$service_cidr" ] || say "service-cidr: $service_cidr"
  } | put @local "$K3S_CONFIG" 0644
  # Taking tests, the primary pulls a job's image by the cluster registry's name, as a node does:
  # the same mapping, read by k3s at the restart below. One this tool did not write is left alone.
  if [ "$schedulable" = 1 ]; then
    if ! dry && [ -e "$K3S_REGISTRIES" ] && ! grep -qs "$MARKER" "$K3S_REGISTRIES"; then
      warn "$K3S_REGISTRIES exists and was not written by this tool; not touching it: a job on the primary may not find its image"
    else
      registries_yaml "$primary" | put @local "$K3S_REGISTRIES" 0644
    fi
  fi
  on @local "sudo -n env $env sh $INSTALLER server"
  # On a machine that already runs this version the installer changes nothing and so does not
  # restart the service: a new setting in the configuration file would never take effect.
  if [ "$was_installed" = 1 ]; then on @local "sudo -n systemctl restart k3s"; fi
  if dry; then
    plan @local "wait for the node to be Ready; copy /etc/rancher/k3s/k3s.yaml to $KUBECONFIG_FILE with the server set to https://$primary:6443"
    if [ "$schedulable" = 1 ]; then plan @local "kubectl taint node <primary> CriticalAddonsOnly=true:NoExecute- (test jobs may run here, after the test nodes; $reserve_cpus CPU and $reserve_mem kept for the cluster)"
    else plan @local "kubectl taint node <primary> --overwrite CriticalAddonsOnly=true:NoExecute (no test job runs here)"; fi
    return
  fi
  local i=0
  until sudo -n k3s kubectl wait --for=condition=Ready node --all --timeout=10s >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -lt 30 ] || die "the k3s server did not become Ready; see: sudo journalctl -u k3s"
    sleep 5
  done
  kubeconfig_copy "$primary"
  # k3s puts a node's taints on it when it first registers, and leaves them after: a primary
  # that already exists keeps the one it was made with. Set it to what the setting says now.
  node=$(kc get nodes -l "$LABEL/role=primary" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  if [ -n "$node" ]; then
    if [ "$schedulable" = 1 ]; then
      kc taint node "$node" CriticalAddonsOnly=true:NoExecute- >/dev/null 2>&1 || true
      say "the primary $node takes test jobs, after the test nodes; $reserve_cpus CPU and $reserve_mem are kept for the cluster"
    else
      kc taint node "$node" --overwrite CriticalAddonsOnly=true:NoExecute >/dev/null
    fi
  fi
  say "$primary" >"$STATE/primary"
  k3s --version | awk 'NR==1 {print $3}' >"$STATE/k3s-version"
  say "k3s server $(cat "$STATE/k3s-version") is up on $primary; kubeconfig: $KUBECONFIG_FILE"
  say "Next: make cluster-join"
}

cmd_cluster_join() {
  local sel name addr _user role rcpu rmem was_joined primary ver token='' failed=0
  sel=$(nodes_selected)
  if dry; then
    primary=$(cat "$STATE/primary" 2>/dev/null || setting PRIMARY_ADDR primary_addr '<primary address>')
    ver=$(cat "$STATE/k3s-version" 2>/dev/null || echo '<server version>')
  else
    [ -f "$STATE/primary" ] && [ -f "$STATE/k3s-version" ] || die "run make cluster-init first"
    primary=$(cat "$STATE/primary") ver=$(cat "$STATE/k3s-version")
    say "sudo is needed on this machine to read the join token"
    token=$(sudo cat /var/lib/rancher/k3s/server/node-token)
  fi
  fetch_installer
  while read -r name addr _user role rcpu rmem <&3; do
    if [ "$role" != agent ]; then say "$name: role $role, not joined"; continue; fi
    if ! dry; then
      if ! node_ssh "$name" 'sudo -n true' </dev/null 2>/dev/null; then
        warn "$name: no key login or sudo asks for a password; run make node-enroll / node-check"
        failed=1
        continue
      fi
      refuse_foreign_k3s "$name"
    fi
    printf '%s\n' "$token" | put "$name" "$K3S_TOKEN" 0600 secret
    {
      say "# $MARKER — rewritten by make cluster-join"
      say "server: https://$primary:6443"
      say "token-file: $K3S_TOKEN"
      say "node-name: $name"
      say "node-ip: $addr"
      say "node-label: [\"$LABEL/role=test\"]"
      say "kubelet-arg: [\"system-reserved=cpu=$rcpu,memory=$rmem\"]"
    } | put "$name" "$K3S_CONFIG" 0644
    registries_yaml "$primary" | put "$name" "$K3S_REGISTRIES" 0644
    if dry; then
      plan "$name" "sudo -n env INSTALL_K3S_VERSION='$ver' sh -s - agent   < $INSTALLER"
      plan @local "kubectl wait --for=condition=Ready node/$name"
      continue
    fi
    was_joined=$(node_ssh "$name" "systemctl is-active -q k3s-agent && echo 1 || echo 0" </dev/null 2>/dev/null || echo 0)
    if ! node_ssh "$name" "sudo -n env INSTALL_K3S_VERSION='$ver' sh -s - agent" <"$INSTALLER"; then
      warn "$name: the k3s installer failed"
      failed=1
      continue
    fi
    # As on the primary: an unchanged installation is not restarted by the installer, so a
    # changed reserve or registry mapping would not take effect.
    [ "$was_joined" != 1 ] || node_ssh "$name" "sudo -n systemctl restart k3s-agent" </dev/null
    local i=0
    until kc wait --for=condition=Ready "node/$name" --timeout=10s >/dev/null 2>&1; do
      i=$((i + 1))
      if [ "$i" -ge 18 ]; then warn "$name: joined but not Ready yet; check: ssh node, sudo journalctl -u k3s-agent"; failed=1; break; fi
      sleep 5
    done
    [ "$i" -ge 18 ] || say "$name: joined and Ready"
  done 3<<<"$sel"
  [ "$failed" = 0 ] || die "some nodes did not join"
  say "Next: make cluster-status"
}

# ---------------------------------------------------------------- services and registry

# registries_yaml PRIMARY — tells a node's k3s where the cluster's registry name really lives.
registries_yaml() {
  say "# $MARKER — rewritten by make cluster-join and make cluster-registry"
  say "mirrors:"
  say "  $REGISTRY_NAME:"
  say "    endpoint:"
  say "      - \"http://$1:$(registry_port)\""
  # With the cache on, a node asks it for public images first and the public registry after.
  if [ -n "$(image_cache_port)" ]; then
    say "  docker.io:"
    say "    endpoint:"
    say "      - \"http://$1:$(image_cache_port)\""
  fi
}

# port_taken PORT — true when something on this machine already listens there.
port_taken() {
  (ss -Hltn 2>/dev/null || true) | awk '{n=split($4,a,":"); print a[n]}' | grep -x "$1" >/dev/null
}

cmd_cluster_services() {
  if dry; then plan @local "kubectl apply -f $ROOT/runners/k8s/base   (namespace, priority classes)"; return; fi
  kc apply -f "$ROOT/runners/k8s/base"
}

# node_registry NAME PRIMARY — write the registry mapping on a node; restart its agent only if
# the file changed. Running pods are not affected by an agent restart.
node_registry() {
  local name=$1 want have
  want=$(registries_yaml "$2")
  if ! dry; then
    have=$(node_ssh "$name" "cat $K3S_REGISTRIES 2>/dev/null || true" </dev/null)
    if [ "$have" = "$want" ]; then say "$name: registry mapping already in place"; return 0; fi
    if [ -n "$have" ] && ! printf '%s' "$have" | grep "$MARKER" >/dev/null; then
      warn "$name: $K3S_REGISTRIES exists and was not written by this tool; not touching it"
      return 1
    fi
  fi
  printf '%s\n' "$want" | put "$name" "$K3S_REGISTRIES" 0644
  on "$name" "if systemctl is-active -q k3s-agent; then sudo -n systemctl restart k3s-agent; fi" </dev/null
  dry || say "$name: registry mapping written, agent restarted"
}

cmd_cluster_registry() {
  local sel name _a _u role _rest primary port cache failed=0
  port=$(registry_port)
  cache=$(image_cache_port)
  primary=$(cat "$STATE/primary" 2>/dev/null || setting PRIMARY_ADDR primary_addr '')
  cmd_cluster_services
  if dry; then
    plan @local "kubectl apply   < $ROOT/runners/k8s/registry/registry.yaml (port $port, name $REGISTRY_NAME)"
    if [ -n "$cache" ]; then plan @local "kubectl apply   < $ROOT/runners/k8s/registry/image-cache.yaml (port $cache, cache of the public registry)"
    else plan @local "kubectl delete deployment image-cache   (if present: image_cache_port is not set)"; fi
  else
    [ -n "$primary" ] || die "run make cluster-init first"
    if ! kc -n "$LABEL" get deployment registry >/dev/null 2>&1 && port_taken "$port"; then
      die "port $port is already in use on this machine; set registry_port in $CONF"
    fi
    sed -e "s/__REGISTRY_PORT__/$port/g" -e "s/__REGISTRY_NAME__/$REGISTRY_NAME/g" \
      "$ROOT/runners/k8s/registry/registry.yaml" | kc apply -f -
    kc -n "$LABEL" rollout status deployment/registry --timeout=180s
    if [ -n "$cache" ]; then
      if ! kc -n "$LABEL" get deployment image-cache >/dev/null 2>&1 && port_taken "$cache"; then
        die "port $cache is already in use on this machine; set image_cache_port in $CONF"
      fi
      sed -e "s/__IMAGE_CACHE_PORT__/$cache/g" "$ROOT/runners/k8s/registry/image-cache.yaml" | kc apply -f -
      kc -n "$LABEL" rollout status deployment/image-cache --timeout=180s
    else
      kc -n "$LABEL" delete deployment image-cache --ignore-not-found
    fi
  fi
  if [ -f "$CONF" ] && grep -q '^node ' "$CONF"; then
    sel=$(nodes_selected)
    while read -r name _a _u role _rest <&3; do
      [ "$role" = agent ] || continue
      node_registry "$name" "$primary" || failed=1
      if ! dry && ! node_ssh "$name" "curl -sf -m 5 -o /dev/null http://$primary:$port/v2/" </dev/null; then
        warn "$name: cannot reach the registry at http://$primary:$port"
        failed=1
      fi
    done 3<<<"$sel"
  fi
  dry && return
  [ "$failed" = 0 ] || die "the registry is not usable from every node"
  say "registry ready. Push from this machine to localhost:$port/<name>:<tag>; pods use $REGISTRY_NAME/<name>:<tag>"
  [ -z "$cache" ] || say "image cache ready on port $cache: jobs and nodes ask it for public images first"
}

# cluster_nodes — one line per node of the cluster: name ready(True|False) scheduling(on|off)
# power(- | poweroff | reboot) role. PRIMARY_FACILITATOR_CLUSTER_FILE replaces the cluster with a
# file of such lines, for tests.
cluster_nodes() {
  if [ -n "${PRIMARY_FACILITATOR_CLUSTER_FILE:-}" ]; then cat "$PRIMARY_FACILITATOR_CLUSTER_FILE"; return; fi
  kc get nodes -o go-template='{{range .items}}{{.metadata.name}} {{range .status.conditions}}{{if eq .type "Ready"}}{{.status}}{{end}}{{end}} {{if .spec.unschedulable}}off{{else}}on{{end}} {{or (index .metadata.annotations "primary-facilitator/power") "-"}} {{or (index .metadata.labels "primary-facilitator/role") "-"}}{{"\n"}}{{end}}'
}

# What the operator recorded against what the cluster has, one line per machine that is not
# simply working, and a count.
machines_report() {
  local state recorded=''
  state=$(cluster_nodes)
  [ ! -f "$CONF" ] || recorded=$(awk '$1 == "node" && ($5 == "" || $5 == "agent") { print $2 }' "$CONF")
  {
    for name in $recorded; do
      printf '%s\n' "$state" | awk -v n="$name" '
        $1 == n { found = 1
          if ($4 == "poweroff" && $2 == "True") print n, "held", "switched on again and still held back: make node-resume"
          else if ($4 == "poweroff") print n, "off", "powered off with node-poweroff: make node-wake, or switch it on and make node-resume"
          else if ($2 != "True") print n, "down", "joined but not answering: make node-check NODE=" n
          else if ($3 == "off") print n, "held", "ready but out of scheduling: make node-resume NODE=" n
          else print n, "ready", "" }
        END { if (!found) print n, "unjoined", "recorded but not in the cluster: make cluster-join NODE=" n }'
    done
    # The primary is no recorded machine, so node-resume cannot name it.
    printf '%s\n' "$state" | awk '$5 == "primary" && $3 == "off" { print $1, "held", "the primary, out of scheduling: primary-facilitator kubectl uncordon " $1 }'
    printf '%s\n' "$state" | awk -v r=" $(printf '%s' "$recorded" | tr '\n' ' ') " \
      '$5 == "test" && index(r, " " $1 " ") == 0 { print $1, "unrecorded", "in the cluster but not in the configuration: add it with make node-add, or remove it with kubectl delete node" }'
  } | awk '
    { count[$2]++; total++ }
    $2 != "ready" { name = $1; $1 = $2 = ""; sub(/^ +/, ""); lines = lines sprintf("  %-14s %s\n", name, $0) }
    END {
      printf "machines: %d ready", count["ready"]
      if (count["off"]) printf ", %d powered off", count["off"]
      if (count["down"]) printf ", %d not answering", count["down"]
      if (count["held"]) printf ", %d out of scheduling", count["held"]
      if (count["unjoined"]) printf ", %d not joined", count["unjoined"]
      if (count["unrecorded"]) printf ", %d not recorded", count["unrecorded"]
      printf "\n%s", lines }'
}

# What one machine is doing right now, as one line: load, processors, memory used and total (MB),
# swap used (MB), hottest sensor (C), first fan (rpm). Read-only; FAN_DIR and HWMON_DIR are
# replaced before use, as is CPU_DIR: the last field is the highest clock the processor is allowed
# now, in percent of its own highest. The fan is the controller node-fan drives, else the first any sensor chip
# reports: "-" then means no fan can be read on that machine at all.
USAGE_PROBE='echo "$(cut -d" " -f1 /proc/loadavg) $(nproc) $(awk "/^MemTotal:/{t=\$2} /^MemAvailable:/{a=\$2} /^SwapTotal:/{st=\$2} /^SwapFree:/{sf=\$2} END{printf \"%d %d %d\", (t-a)/1024, t/1024, (st-sf)/1024}" /proc/meminfo) $(cat HWMON_DIR/hwmon*/temp*_input 2>/dev/null | sort -n | tail -n 1 | awk "{printf \"%d\", \$1/1000}" | grep . || echo -) $(cat FAN_DIR/fan1_input 2>/dev/null || cat HWMON_DIR/hwmon*/fan*_input 2>/dev/null | head -n 1 | grep . || echo -) $(cut -d" " -f2 /proc/loadavg) $({ cat CPU_DIR/intel_pstate/max_perf_pct 2>/dev/null; for f in CPU_DIR/cpu[0-9]*/cpufreq; do m=$(cat $f/scaling_max_freq 2>/dev/null); i=$(cat $f/cpuinfo_max_freq 2>/dev/null); [ -z "$m" ] || [ -z "$i" ] || echo $((m * 100 / i)); done; } | sort -n | head -n 1 | grep . || echo -)"'

# Reserved against really used, per machine: what jobs asked for next to what the machine is
# doing. The reserved figures come from the cluster, the rest from each machine over SSH.
cmd_cluster_usage() {
  local cpu_dir=${PRIMARY_FACILITATOR_CPU_DIR:-/sys/devices/system/cpu}
  if dry; then plan @local "read-only: per machine, CPU and memory reserved by jobs (from the cluster) and load, memory, swap, temperature and fan (over SSH)"; return; fi
  local fan_dir=${PRIMARY_FACILITATOR_FAN_DIR:-/sys/devices/platform/applesmc.768} hwmon=${PRIMARY_FACILITATOR_HWMON_DIR:-/sys/class/hwmon} probe cap name _addr _rest got
  probe=${USAGE_PROBE//FAN_DIR/$fan_dir}
  probe=${probe//HWMON_DIR/$hwmon}
  probe=${probe//CPU_DIR/$cpu_dir}
  cap=$(node_capacity --reserved || true)
  {
    while read -r name _addr _rest; do
      got=$(node_ssh "$name" "$probe" </dev/null 2>/dev/null) || got=''
      printf '%s %s %s\n' "$name" "$(printf '%s\n' "$cap" | awk -v n="$name" '$1 == n { print $2, $3, $4, $5; f = 1 } END { if (!f) print "- - - -" }')" "${got:-down}"
    done < <(nodes_selected)
    # The primary: what jobs reserved there when it takes tests, else nothing to reserve.
    [ -n "$NODE" ] || printf '(this-machine) %s %s\n' \
      "$(printf '%s\n' "$cap" | awk -v n="$(kc get nodes -l "$LABEL/role=primary" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)" '$1 == n { print $2, $3, $4, $5; f = 1 } END { if (!f) print "- - - -" }')" \
      "$(sh -c "$probe" 2>/dev/null || echo down)"
  } | awk '
    BEGIN { printf "%-15s %5s %9s %6s %5s  %9s %11s %5s %7s %5s %6s  %s\n", "NODE", "CPUS", "RESERVED", "LOAD", "BUSY", "RESERVED", "MEMORY", "USED", "SWAP", "HOT", "FAN", "NOTE" }
    $6 == "down" { printf "%-15s %s\n", $1, "not answering over SSH"; next }
    {
      rc = ($2 == "-") ? "-" : sprintf("%.1f/%.1f", ($2 - $4) / 1000, $2 / 1000)
      rm = ($2 == "-") ? "-" : sprintf("%.1f/%.1fG", ($3 - $5) / 1024, $3 / 1024)
      note = ""
      if ($10 > 1024) note = note " swapping"
      if ($6 > $7) note = note " overloaded"
      if ($11 != "-" && $11 >= 85) note = note " hot"
      # Hot with no fan to read: nothing would show a fan that stopped (met: a node at 92 C whose
      # board reports no fan at all). Look at the machine.
      if ($11 != "-" && $11 >= 85 && $12 == "-") note = note " no-fan-reading"
      # Allowed less than its full clock: by its heat, or, on a cool machine, for no reason that still
      # holds (met: a thermal daemon restarted while it held the clock down took that for the normal
      # state, and a node ran at 2.2 of 3.7 GHz for two days with every stage half as long again).
      if ($14 != "" && $14 != "-" && $14 < 95) note = note (($11 != "-" && $11 >= 80) ? " slowed-by-heat-to-" : " clock-held-at-") $14 "%"
      # Working with nothing reserved, and not just the fading load of a run that has ended:
      # then the one-minute load is well under the five-minute one.
      if ($2 != "-" && $4 == $2 && $6 > 1 && $6 >= 0.8 * $13) note = note " busy-outside-the-cluster"
      printf "%-15s %5d %9s %6.2f %4d%%  %9s %11s %4d%% %6.1fG %4s %6s %s\n", $1, $7, rc, $6, 100 * $6 / $7, rm, sprintf("%.1f/%.1fG", $8 / 1024, $9 / 1024), 100 * $8 / $9, $10 / 1024, ($11 == "-" ? "-" : $11 "C"), $12, note
    }'
  say
  say "RESERVED: what running jobs asked for, of what the machine offers. LOAD, BUSY, MEMORY, SWAP: what the machine is really doing, whoever started it."
  say "hot: a sensor at 85 C or more. no-fan-reading: hot, and no fan can be read on that machine, so a stopped fan would not show."
  say "slowed-by-heat-to-N%: its clock is held down while it is hot. clock-held-at-N%: held down although it is cool: runbook 6, 'A machine is slower than it was'."
}

# The machines and the queue now, then what the recorded runs of the last HOURS say. Without the
# cluster, or a machine, the record still answers: that is when it is wanted most.
cmd_cluster_report() {
  local hours=${HOURS:-72} project=${PROJECT:-} dir
  [[ $hours =~ ^[1-9][0-9]{0,3}$ ]] || die "HOURS must be a whole number of hours, 1 to 9999: $hours"
  [[ $project =~ ^[a-z0-9-]*$ ]] || die "PROJECT must be a project's name: $project"
  [ -z "$project" ] || [ -d "$STATE/benchmarks/$project" ] || die "no runs of a project '$project' are recorded (make project-list)"
  if dry; then plan @local "read-only: nodes, usage and queue now (from the cluster and over SSH); the runs recorded in $STATE/benchmarks/${project:-*}/runs.tsv in the last $hours hours, and the logs of those that failed"; return; fi
  dir=$(mktemp -d)
  # Side by side: each waits for other machines.
  (kc --request-timeout=10s get nodes) >"$dir/nodes" 2>&1 &
  (NODE='' cmd_cluster_usage) >"$dir/usage" 2>&1 &
  "$ROOT/scripts/test.sh" queue >"$dir/queue" 2>&1 &
  node_capacity >"$dir/capacity" 2>/dev/null || true
  wait
  say "Now ($(date -u '+%Y-%m-%d %H:%M') UTC)"
  say
  cat "$dir/nodes"
  say
  sed '/^$/,$d' "$dir/usage"  # without its legend: make cluster-usage prints it
  say
  cat "$dir/queue"
  say
  python3 "$ROOT/scripts/report.py" --state "$STATE" --hours "$hours" --project "$project" <"$dir/capacity"
  rm -rf "$dir"
}

cmd_cluster_status() {
  if dry; then plan @local "kubectl get nodes; per node: allocatable and requested CPU and memory"; return; fi
  local lost
  lost=$(address_lost)
  [ -z "$lost" ] || die "this machine no longer has the address the cluster was formed on ($lost): its network cable is unplugged or it is on another network. The cluster answers again when the address is back; nothing needs re-installing"
  kc get nodes -o wide -L "$LABEL/role"
  say
  kc describe nodes | awk '
    /^Name:/ { name = $2 }
    /^Allocatable:/ { sec = "a"; next }
    /^Allocated resources:/ { sec = "r"; next }
    /^[A-Z]/ { sec = "" }
    sec == "a" && $1 == "cpu:" { acpu[name] = $2 }
    sec == "a" && $1 == "memory:" { amem[name] = $2 }
    sec == "r" && $1 == "cpu" { rcpu[name] = $2 " " $3 }
    sec == "r" && $1 == "memory" { rmem[name] = $2 " " $3; order[++n] = name }
    END {
      printf "%-16s %-10s %-16s %-14s %s\n", "NODE", "ALLOC_CPU", "REQUESTED_CPU", "ALLOC_MEM", "REQUESTED_MEM"
      for (i = 1; i <= n; i++) { k = order[i]; printf "%-16s %-10s %-16s %-14s %s\n", k, acpu[k], rcpu[k], amem[k], rmem[k] }
    }'
  machines_report
  lost=$(overlay_lost)
  [ -z "$lost" ] || warn "this machine has lost its route to $lost node(s) on the cluster's own network (its network interface went down at some point): pods on those nodes cannot reach the cluster's name service or a project's source. Fix: sudo systemctl restart k3s"
  kc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{range .status.conditions[?(@.status=="True")]} {.type}{end}{"\n"}{end}' |
    awk '{ bad = ""; for (i = 2; i <= NF; i++) if ($i != "Ready") bad = bad " " $i; if (bad != "") printf "warning: %s reports%s — pods are being evicted or refused there\n", $1, bad }'
  say
  if kc -n "$LABEL" get deployment registry >/dev/null 2>&1; then
    if curl -sf -m 5 -o /dev/null "http://localhost:$(registry_port)/v2/"; then
      say "registry: up on port $(registry_port); pods use $REGISTRY_NAME/<name>:<tag>; holds $(curl -sf -m 5 "http://localhost:$(registry_port)/v2/_catalog")"
    else say "registry: deployed but not answering on port $(registry_port)"; fi
  else say "registry: not deployed (make cluster-registry)"; fi
  local cache
  if kc -n "$LABEL" get deployment image-cache >/dev/null 2>&1; then
    cache=$(kc -n "$LABEL" get deployment image-cache -o jsonpath='{.spec.template.spec.containers[0].ports[0].containerPort}')
    if curl -sf -m 5 -o /dev/null "http://localhost:$cache/v2/"; then
      say "image cache: up on port $cache; jobs and nodes ask it for public images first"
    else say "image cache: deployed but not answering on port $cache"; fi
    [ "$cache" = "$(image_cache_port)" ] || say "image cache: runs on port $cache but image_cache_port says '$(image_cache_port)' — re-run make cluster-registry"
  elif [ -n "$(image_cache_port)" ]; then say "image cache: image_cache_port is set but the cache is not deployed (make cluster-registry)"; fi
}

leave_one() { # NAME
  local name=$1 reachable=1
  dry || node_ssh "$name" true </dev/null 2>/dev/null || reachable=0
  if [ "$reachable" = 0 ] && [ "${FORCE:-0}" != 1 ]; then
    die "$name does not answer over SSH, so k3s cannot be uninstalled there. To remove it from the cluster anyway: add FORCE=1"
  fi
  if dry; then
    plan @local "kubectl drain $name --ignore-daemonsets --delete-emptydir-data; kubectl delete node $name"
  elif [ -f "$KUBECONFIG_FILE" ] && kc get "node/$name" >/dev/null 2>&1; then
    if [ "$reachable" = 1 ]; then
      kc drain "$name" --ignore-daemonsets --delete-emptydir-data --timeout=120s || warn "$name: drain did not finish cleanly"
    fi
    kc delete "node/$name"
  fi
  if [ "$reachable" = 0 ]; then
    say "$name: removed from the cluster without contacting it. k3s is still installed there; when it is"
    say "    reachable again, run make cluster-leave NODE=$name once more to uninstall it, or make cluster-join to bring it back"
    return 0
  fi
  on "$name" "if grep -qs '$MARKER' $K3S_CONFIG; then if [ -x /usr/local/bin/k3s-agent-uninstall.sh ]; then sudo -n /usr/local/bin/k3s-agent-uninstall.sh; fi; sudo -n rm -f $K3S_CONFIG $K3S_TOKEN; if grep -qs '$MARKER' $K3S_REGISTRIES; then sudo -n rm -f $K3S_REGISTRIES; fi; else echo 'no k3s installed by this tool here'; fi" </dev/null
  dry || say "$name: left the cluster"
}

cmd_cluster_leave() {
  need_node
  local sel name _rest
  sel=$(nodes_selected)
  while read -r name _rest <&3; do leave_one "$name"; done 3<<<"$sel"
}

cmd_cluster_destroy() {
  NODE=
  confirm "Remove k3s from every node and from this machine?"
  local sel name _a _u role _rest
  if [ -f "$CONF" ] && grep -q '^node ' "$CONF"; then
    sel=$(nodes_selected)
    while read -r name _a _u role _rest <&3; do
      [ "$role" = agent ] && leave_one "$name"
    done 3<<<"$sel"
  fi
  if dry; then
    plan @local "sudo /usr/local/bin/k3s-uninstall.sh   (only if this tool installed it); sudo rm -rf $REGISTRY_DATA   (the registry's images: runner images are built again, mirrored ones put back with make image-mirror AGAIN=1); rm $KUBECONFIG_FILE"
    return
  fi
  if grep -qs "$MARKER" "$K3S_CONFIG"; then
    [ ! -x /usr/local/bin/k3s-uninstall.sh ] || sudo /usr/local/bin/k3s-uninstall.sh
    sudo rm -f "$K3S_CONFIG"
    sudo rm -rf "$REGISTRY_DATA"
  else
    say "no k3s server installed by this tool on this machine"
  fi
  rm -f "$KUBECONFIG_FILE" "$STATE/primary" "$STATE/k3s-version"
  # What was prepared for each project went with the cluster.
  rm -rf "${STATE:?}/ensured"
  say "cluster removed; nodes stay enrolled (make node-forget NODE=… removes access)"
  # The registry went with it: say what to put back once a cluster is formed again.
  if ls "$STATE"/mirrors/* >/dev/null 2>&1; then
    say "the registry's images went with it; after cluster-init and cluster-registry, for each project: make image-build image-push PROJECT=…, and make image-mirror AGAIN=1 PROJECT=… for $(cd "$STATE/mirrors" && ls | tr '\n' ' ')"
  fi
}

# ---------------------------------------------------------------- upgrade

# k3s_target — the version to upgrade to: K3S_VERSION, else k3s_version, else what the channel
# (k3s_channel, default stable) points at now.
k3s_target() {
  local v ch
  v=$(setting K3S_VERSION k3s_version "")
  if [ -z "$v" ]; then
    ch=$(setting K3S_CHANNEL k3s_channel stable)
    [[ $ch =~ ^[A-Za-z0-9.-]+$ ]] || die "bad K3S_CHANNEL"
    v=$(curl -sS -m 20 -o /dev/null -w '%{redirect_url}' "${K3S_CHANNEL_URL:-https://update.k3s.io/v1-release/channels}/$ch") ||
      die "could not ask which version the k3s channel '$ch' points at; pass K3S_VERSION=v1.X.Y+k3sN"
    v=${v##*/}
  fi
  [[ $v =~ ^v[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.+-]*$ ]] || die "K3S_VERSION must look like v1.33.1+k3s1: '$v'"
  printf '%s\n' "$v"
}

# minor_of VERSION — 37 for v1.37.3+k3s1.
minor_of() { printf '%s\n' "$1" | sed 's/^v[0-9]*\.\([0-9]*\)\..*/\1/'; }

# older A B — true when version A sorts before version B.
older() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]; }

# kubelet_version NODE — the k3s version a node of the cluster reports, empty if it is not there.
kubelet_version() { kc get "node/$1" -o jsonpath='{.status.nodeInfo.kubeletVersion}' 2>/dev/null || true; }

# wait_version NODE VERSION — until the node is Ready and reports VERSION, at most 3 minutes.
wait_version() {
  local i=0
  until [ "$(kubelet_version "$1")" = "$2" ] && kc wait --for=condition=Ready "node/$1" --timeout=10s >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -lt 18 ] || return 1
    sleep 5
  done
}

# Upgrade k3s: the server on this machine first, then each test node in turn — cordoned, drained,
# upgraded, checked Ready at the new version and given back to the scheduler before the next one.
# A node already at the version is passed over, so running it again after a stop carries on.
cmd_cluster_upgrade() {
  local target current primary_node sel name _a _u role _rest have busy left=0
  if dry; then current=$(cat "$STATE/k3s-version" 2>/dev/null || echo '<server version>')
  else
    [ -f "$STATE/k3s-version" ] && have_cluster || die "no cluster to upgrade: run make cluster-init first"
    current=$(cat "$STATE/k3s-version")
  fi
  target=$(k3s_target)
  if [ "$current" != '<server version>' ]; then
    ! older "$target" "$current" || die "k3s cannot go back: the cluster runs $current, asked for $target"
    [ $(($(minor_of "$target") - $(minor_of "$current"))) -le 1 ] ||
      die "$current to $target skips a minor version, which Kubernetes does not support; go one minor at a time: K3S_VERSION=v1.$(($(minor_of "$current") + 1)).<patch>+k3s<n>"
  fi
  sel=$(nodes_selected 2>/dev/null | awk '$4 == "agent"' || true)
  if dry; then
    plan @local "curl -sfL $INSTALLER_URL -o $INSTALLER   (a fresh installer for the new version)"
    plan @local "sudo -n env INSTALL_K3S_VERSION='$target' sh $INSTALLER server; wait until this node is Ready at $target"
    while read -r name _rest; do
      [ -n "$name" ] || continue
      plan @local "kubectl cordon $name; kubectl drain $name --ignore-daemonsets --delete-emptydir-data"
      plan "$name" "sudo -n env INSTALL_K3S_VERSION='$target' sh -s - agent   < $INSTALLER"
      plan @local "wait until $name is Ready at $target; kubectl uncordon $name"
    done <<<"$sel"
    return 0
  fi
  if [ -z "$(kc get nodes -o jsonpath='{range .items[*]}{.status.nodeInfo.kubeletVersion}{"\n"}{end}' | grep -vxF "$target" || true)" ]; then
    say "every node already runs k3s $target; nothing to upgrade"
    return 0
  fi
  # A drained node loses what runs on it: runs, and stacks kept for clients.
  refuse_running_runs "$(kc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')"
  busy=$(kc get pods -A -l "$LABEL/part=stack" --field-selector=status.phase=Running \
    -o jsonpath='{range .items[*]}{.spec.nodeName} {.metadata.namespace}/{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
  [ -z "$busy" ] || [ "${FORCE:-0}" = 1 ] ||
    die "stacks kept for clients are running and would be stopped; take them down (primary-facilitator stack down), or add FORCE=1:
$(printf '%s\n' "$busy" | sed 's/^/  /')"
  confirm "Upgrade k3s from $current to $target: this machine first, then $(printf '%s\n' "$sel" | awk '{ printf "%s ", $1 }')one at a time, each drained?"

  rm -f "$INSTALLER"
  fetch_installer
  primary_node=$(kc get nodes -l "$LABEL/role=primary" -o jsonpath='{.items[0].metadata.name}')
  [ -n "$primary_node" ] || die "no node carries the label $LABEL/role=primary; is this the primary?"
  if [ "$(kubelet_version "$primary_node")" = "$target" ]; then
    say "$primary_node (this machine): already at $target"
  else
    say "sudo is needed on this machine to upgrade the k3s server"
    sudo -v
    on @local "sudo -n env INSTALL_K3S_VERSION='$target' sh $INSTALLER server"
    wait_version "$primary_node" "$target" ||
      die "the k3s server did not come back Ready at $target within 3 minutes; see: sudo journalctl -u k3s. The test nodes were not touched"
    say "$primary_node (this machine): upgraded to $target and Ready"
  fi
  say "$target" >"$STATE/k3s-version"
  # k3s renews its certificates when it starts, within 120 days of their end; the copy is ours to renew.
  kubeconfig_copy "$(cat "$STATE/primary")"

  while read -r name _a _u role _rest <&3; do
    [ -n "$name" ] || continue
    have=$(kubelet_version "$name")
    if [ -z "$have" ]; then say "$name: not in the cluster; make cluster-join NODE=$name brings it in at $target"; continue; fi
    if [ "$have" = "$target" ]; then say "$name: already at $target"; continue; fi
    if ! kc wait --for=condition=Ready "node/$name" --timeout=5s >/dev/null 2>&1 || ! node_ssh "$name" 'sudo -n true' </dev/null 2>/dev/null; then
      warn "$name: not Ready, or no key login with sudo; left at $have. Run make cluster-upgrade again when it is back"
      left=1
      continue
    fi
    kc cordon "$name" >/dev/null
    if ! kc drain "$name" --ignore-daemonsets --delete-emptydir-data --timeout=300s >/dev/null; then
      kc uncordon "$name" >/dev/null
      die "$name: could not be drained within 5 minutes; it is back in scheduling at $have. The nodes after it were not touched"
    fi
    say "$name: drained, upgrading from $have"
    node_ssh "$name" "sudo -n env INSTALL_K3S_VERSION='$target' sh -s - agent" <"$INSTALLER" ||
      die "$name: the k3s installer failed; the node stays out of scheduling. After fixing it: make cluster-upgrade (or primary-facilitator kubectl uncordon $name)"
    wait_version "$name" "$target" ||
      die "$name: not Ready at $target within 3 minutes; it stays out of scheduling and the nodes after it were not touched. See on it: sudo journalctl -u k3s-agent"
    kc uncordon "$name" >/dev/null
    say "$name: upgraded to $target, Ready and schedulable"
  done 3<<<"$sel"
  [ "$left" = 0 ] || die "some nodes were left at the old version (above)"
  say "the cluster runs k3s $target. Next: make cluster-status"
}

case ${1:-} in
  init) cmd_cluster_init ;;
  upgrade) cmd_cluster_upgrade ;;
  join) cmd_cluster_join ;;
  status) cmd_cluster_status ;;
  usage) cmd_cluster_usage ;;
  report) cmd_cluster_report ;;
  machines) machines_report ;;
  services) cmd_cluster_services ;;
  registry) cmd_cluster_registry ;;
  leave) cmd_cluster_leave ;;
  destroy) cmd_cluster_destroy ;;
  *) die "usage: $0 init|join|status|usage|report|services|registry|leave|destroy|upgrade" ;;
esac
