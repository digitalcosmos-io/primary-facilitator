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
  if [ -n "${PF_NODE_PASSWORD:-}" ]; then
    PASSWORD=$PF_NODE_PASSWORD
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
  sudo_rule=$(setting SUDO_RULE sudo_rule 1)

  if [ ! -f "$KEY" ]; then
    if dry; then plan @local "ssh-keygen -t ed25519 -N '' -C $LABEL-fleet -f $KEY"
    else
      ensure_local
      ssh-keygen -q -t ed25519 -N '' -C "$LABEL-fleet" -f "$KEY"
      say "created fleet key $KEY"
    fi
  fi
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
  tmp=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  helper=$tmp/askpass
  log=$tmp/log
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nprintf "%%s\\n" "$PF_ASKPASS_VALUE"\n' >"$helper"
  chmod 700 "$helper"

  while read -r name addr user role _c _m <&3; do
    if pf_ssh "$name" true </dev/null 2>/dev/null; then
      say "$name: key login already works"
    else
      need_password
      # ssh-copy-id treats any DRY_RUN in its environment as its own dry-run switch.
      if ! env -u DRY_RUN PF_ASKPASS_VALUE="$PASSWORD" SSH_ASKPASS="$helper" SSH_ASKPASS_REQUIRE=force \
        ssh-copy-id -i "$KEY.pub" -o UserKnownHostsFile="$KNOWN" -o StrictHostKeyChecking=accept-new \
        -o IdentitiesOnly=yes -o NumberOfPasswordPrompts=1 -o ConnectTimeout=10 \
        "$user@$addr" </dev/null >"$log" 2>&1; then
        warn "$name: could not install the key on $user@$addr:"
        sed 's/^/    /' "$log" >&2
        failed=1
        continue
      fi
      if ! pf_ssh "$name" true </dev/null 2>"$log"; then
        warn "$name: key was copied but key-only login fails:"
        sed 's/^/    /' "$log" >&2
        failed=1
        continue
      fi
      say "$name: enrolled (host key $(ssh-keygen -l -F "$addr" -f "$KNOWN" 2>/dev/null | awk '/SHA256/ {print $3; exit}'))"
    fi

    if pf_ssh "$name" 'sudo -n true' </dev/null 2>/dev/null; then
      say "$name: sudo without a password already works"
    elif [ "$sudo_rule" = 1 ]; then
      need_password
      if printf '%s\n' "$PASSWORD" | pf_ssh "$name" "$(sudo_rule_cmd)" >"$log" 2>&1 &&
        pf_ssh "$name" 'sudo -n true' </dev/null 2>>"$log"; then
        say "$name: installed $SUDOERS (passwordless sudo for $user; removed by node-forget)"
      else
        warn "$name: could not install the sudo rule:"
        sed 's/^/    /' "$log" >&2
        failed=1
      fi
    else
      say "$name: sudo still asks for a password (SUDO_RULE=0); cluster-join will refuse this node"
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
echo "now=$(date +%s)"
EOS
}

# cidr_hits ADDRS — the node addresses (a.b.c.d/len,…) that fall inside the pod or service range.
# Compares on the first two octets, which is exact for the /16 defaults.
cidr_hits() {
  local pod svc
  pod=$(setting CLUSTER_CIDR cluster_cidr 10.42.0.0/16)
  svc=$(setting SERVICE_CIDR service_cidr 10.43.0.0/16)
  printf '%s' "$1" | tr ',' '\n' | awk -F. -v p="${pod%.*.*}" -v s="${svc%.*.*}" \
    '$0 != "" && ($1 "." $2 == p || $1 "." $2 == s) { printf "%s ", $0 }'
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
    if ! out=$(check_snippet | pf_ssh "$name" 'sh -s' 2>/dev/null); then
      printf '%-14s %-8s %-5s %s\n' "$name" "$role" no "not ready: key login to $user@$addr fails (make node-enroll)"
      bad=1
      continue
    fi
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
  local sel name addr user _rest blob
  sel=$(nodes_selected)
  read -r name addr user _rest <<<"$sel"
  blob=$(awk '{print $2}' "$KEY.pub" 2>/dev/null || true)
  if ! dry && pf_ssh "$name" "grep -qs '$MARKER' $K3S_CONFIG" </dev/null 2>/dev/null; then
    die "$name is still set up as a cluster node; run make cluster-leave NODE=$name first"
  fi
  confirm "Remove this machine's access to $name ($user@$addr)?"
  if dry || pf_ssh "$name" true </dev/null 2>/dev/null; then
    on "$name" "sudo -n rm -f $SUDOERS 2>/dev/null; f=\$HOME/.ssh/authorized_keys; if [ -f \"\$f\" ]; then grep -vF '$blob' \"\$f\" > \"\$f.pf-tmp\" || true; cat \"\$f.pf-tmp\" > \"\$f\"; rm -f \"\$f.pf-tmp\"; fi" </dev/null
  else
    warn "$name is not reachable with the fleet key; removing the local record only"
  fi
  if dry; then plan @local "remove $name from $CONF, $KNOWN and $SSH_CONFIG"; return; fi
  awk -v n="$name" '!($1 == "node" && $2 == n)' "$CONF" >"$CONF.tmp" && cat "$CONF.tmp" >"$CONF" && rm -f "$CONF.tmp"
  [ ! -f "$KNOWN" ] || ssh-keygen -q -R "$addr" -f "$KNOWN" >/dev/null 2>&1 || true
  rm -f "$KNOWN.old"
  write_ssh_config
  say "$name: forgotten"
}


case ${1:-} in
  add) cmd_node_add ;;
  enroll) cmd_node_enroll ;;
  check) cmd_node_check ;;
  list) cmd_node_list ;;
  forget) cmd_node_forget ;;
  *) die "usage: $0 add|enroll|check|list|forget" ;;
esac
