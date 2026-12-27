#!/usr/bin/env bash
# Prepare and inspect the primary facilitator: the machine the operator sits at, which holds the
# fleet key and will run the k3s server, the agent sessions and the supervisor.
# Normally run through `make` (see `make help`). Design: docs/implementation-plan.md, stage 0.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# The address this machine uses towards the nodes: the source of the route to the first recorded
# node, else of the default route. A routing-table lookup; nothing is sent.
detect_addr() {
  local target=''
  [ ! -f "$CONF" ] || target=$(awk '$1 == "node" { print $3; exit }' "$CONF")
  command -v ip >/dev/null 2>&1 || return 0
  ip -4 route get "${target:-192.0.2.1}" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1
}

# ---------------------------------------------------------------- primary-init

cmd_primary_init() {
  local addr
  addr=$(setting PRIMARY_ADDR primary_addr "")
  if dry; then
    [ -f "$CONF" ] || plan @local "create $LOCAL (mode 700) and $CONF from $CONF_EXAMPLE"
    ensure_key
    [ -n "$addr" ] || plan @local "set primary_addr = $(detect_addr) in $CONF"
    return
  fi
  ensure_local
  ensure_key
  chmod 600 "$CONF" "$KEY"
  if [ "$addr" != "$(conf_get primary_addr)" ] || [ -z "$addr" ]; then
    [ -n "$addr" ] || addr=$(detect_addr)
    [[ $addr =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
      die "could not work out this machine's LAN address; run: make primary-init PRIMARY_ADDR=<address the nodes reach it on>"
    conf_set primary_addr "$addr"
    say "recorded primary_addr = $addr"
  fi
  if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 && ! git -C "$ROOT" check-ignore -q "$CONF"; then
    warn "$CONF is not ignored by git: keys and addresses could be committed"
  fi
  say "primary initialised: configuration $CONF, address $(conf_get primary_addr)"
  say "Next: make primary-check, then make node-add NAME=… ADDR=… SSH_USER=…"
}

# ---------------------------------------------------------------- primary-check

# tool STATUS_IF_MISSING NAME WHY
tool() {
  if have "$2"; then row ok "$2" "$(command -v "$2")"; else row "$1" "$2" "not found — $3"; fi
}

# Does the cluster report disk pressure on a node right now (no cluster: no).
have_pressure() {
  [ -f "$KUBECONFIG_FILE" ] || return 1
  kc get nodes -o jsonpath='{range .items[*]}{range .status.conditions[?(@.type=="DiskPressure")]}{.status}{"\n"}{end}{end}' 2>/dev/null | grep -x True >/dev/null
}

# credentials_row — how long this tool's copy of the cluster's credentials still holds.
credentials_row() {
  local end days
  [ -f "$KUBECONFIG_FILE" ] && have openssl || return 0
  end=$(sed -n 's/^ *client-certificate-data: *//p' "$KUBECONFIG_FILE" | base64 -d 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | sed 's/^notAfter=//' || true)
  [ -n "$end" ] || return 0
  days=$((($(date -d "$end" +%s 2>/dev/null || echo 0) - $(date +%s)) / 86400))
  if [ "$days" -lt 0 ]; then row FAIL credentials "the cluster's credentials ended on $end: make cluster-init renews them"
  elif [ "$days" -lt 90 ]; then row warn credentials "the cluster's credentials end in $days days ($end), and every command with them: make cluster-init renews them"
  else row ok credentials "valid until $end"; fi
}

cmd_primary_check() {
  local os addr v k3s busy hits mem disk pct floor live me sync sleep_mode agent_cli code_cli
  if dry; then plan @local "read-only checks of this machine: tools, resources, ports, k3s, configuration"; return; fi
  printf '%-5s %-18s %s\n' STATE CHECK DETAIL

  # --- configuration
  if [ -f "$CONF" ]; then row ok configuration "$CONF"; else row FAIL configuration "missing — run: make primary-init"; fi
  if [ -f "$KEY" ]; then
    if [ "$(find "$KEY" -perm -077 2>/dev/null)" ]; then row FAIL fleet-key "$KEY is readable by others — chmod 600"
    else row ok fleet-key "$KEY"; fi
  else row FAIL fleet-key "missing — run: make primary-init"; fi
  if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    if git -C "$ROOT" check-ignore -q "$LOCAL/x"; then row ok git-ignore "$LOCAL is ignored"
    else row FAIL git-ignore "$LOCAL is not ignored by git"; fi
  fi

  # --- machine
  os=$(uname -s)
  # shellcheck disable=SC1091
  if [ "$os" = Linux ]; then row ok os "$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Linux}") $(uname -m)"
  else row FAIL os "$os — the k3s server needs Linux"; fi
  row info cpus "$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo '?')"
  if [ "$os" = Linux ]; then
    mem=$(awk '/^MemTotal/ {printf "%.0f", $2/1048576}' /proc/meminfo)
    if [ "$mem" -ge 4 ]; then row ok memory "${mem} GB"; else row warn memory "${mem} GB — little room beside agent sessions and the k3s server"; fi
    if [ -f /sys/fs/cgroup/cgroup.controllers ]; then row ok cgroup v2; else row warn cgroup "v1 — k3s prefers v2"; fi
  fi
  disk=$(df -Pk / | awk 'NR==2 {printf "%.0f", $4/1048576}')
  pct=$(df -Pk / | awk 'NR==2 {printf "%.0f", $4 * 100 / $2}')
  # The floor counts only once the running kubelet has it: written to the file but not yet
  # applied (k3s not restarted) it protects nothing.
  floor=''
  if grep -qs 'eviction-hard' "$K3S_CONFIG"; then
    live=''
    if [ -f "$KUBECONFIG_FILE" ]; then
      me=$(kc get nodes -l "$LABEL/role=primary" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
      [ -z "$me" ] || live=$(kc get --raw "/api/v1/nodes/$me/proxy/configz" 2>/dev/null || true)
    fi
    if [ -z "$live" ] || printf '%s' "$live" | grep '"nodefs.available":"[0-9]*[GM]i"' >/dev/null; then
      floor=$(setting PRIMARY_MIN_FREE_DISK primary_min_free_disk 5Gi)
      floor=${floor%Gi}
    else
      row FAIL disk-floor "primary_min_free_disk is in the k3s configuration but k3s has not been restarted since: sudo systemctl restart k3s"
    fi
  fi
  if [ -z "$floor" ] && [ "$pct" -lt 7 ]; then
    row FAIL disk "${disk} GB free on / is only ${pct}% — below 5% k3s evicts its pods (the registry first) and keeps them out until 15% is free. Re-run make cluster-init to apply primary_min_free_disk, or free space"
  elif [ -z "$floor" ] && [ "$pct" -lt 16 ] && have_pressure; then
    row FAIL disk "${disk} GB free on / (${pct}%) — k3s still reports disk pressure: once below 5% it clears only at 15%. Re-run make cluster-init to apply primary_min_free_disk, or free more space"
  elif [ -n "$floor" ] && [ "$disk" -le "$((floor + 2))" ]; then
    row FAIL disk "${disk} GB free on / — at ${floor} GB k3s evicts its pods (the registry first)"
  elif [ "$disk" -ge 20 ]; then row ok disk "${disk} GB free on / (${pct}%)"
  else row warn disk "${disk} GB free on / — images and worktrees need room"; fi
  if have timedatectl; then
    sync=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)
    if [ "$sync" = yes ]; then row ok clock synchronised; else row warn clock "not synchronised — node certificates depend on time"; fi
  fi
  sleep_mode=''
  if have gsettings; then sleep_mode=$(gsettings get org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 2>/dev/null | tr -d "'" || true); fi
  if [ "$sleep_mode" = suspend ] || [ "$sleep_mode" = hibernate ]; then
    row warn sleep "this machine suspends when idle — no test can be scheduled while it sleeps"
  elif [ -n "$sleep_mode" ]; then row ok sleep "does not suspend when idle on mains power"
  else row info sleep "not checked (no desktop power settings found)"; fi

  # --- tools
  v=$(ssh -V 2>&1 | sed -n 's/^OpenSSH_\([0-9]*\)\.\([0-9]*\).*/\1 \2/p')
  # shellcheck disable=SC2086
  set -- $v
  if [ $# -eq 2 ] && { [ "$1" -gt 8 ] || { [ "$1" -eq 8 ] && [ "$2" -ge 4 ]; }; }; then row ok openssh "$1.$2"
  else row FAIL openssh "8.4 or newer needed for enrolment (found: $(ssh -V 2>&1))"; fi
  tool FAIL ssh-copy-id "needed by node-enroll"
  tool FAIL ssh-keygen "needed for the fleet key"
  tool FAIL curl "needed to fetch the k3s installer"
  tool FAIL git "needed for project checkouts"
  tool FAIL sudo "needed to install the k3s server"
  if have kubectl; then row ok kubectl "$(command -v kubectl)"
  else row info kubectl "not found — the one bundled with k3s is used after cluster-init"; fi
  if ! have docker; then row FAIL docker "not found — needed to build the image jobs run in (and for make dev-test)"
  elif ! docker info >/dev/null 2>&1; then
    row FAIL docker "$(command -v docker) is there, but this user cannot use it: is the service running (systemctl status docker)? Else sudo usermod -aG docker \$USER and sign in again; that group is as good as root on this machine"
  else row ok docker "$(command -v docker)"; fi
  agent_cli=$(setting AGENT_CLI agent_cli claude)
  code_cli=$(setting CODE_HOST_CLI code_host_cli gh)
  if have "$agent_cli"; then row ok agent-cli "$(command -v "$agent_cli") (sign-in not verified)"
  else row warn agent-cli "$agent_cli not found — needed to run agent sessions here"; fi
  if have "$code_cli"; then row ok code-host-cli "$(command -v "$code_cli") (sign-in not verified)"
  else row warn code-host-cli "$code_cli not found — needed to read backlogs and pull requests"; fi

  # --- network and k3s
  credentials_row
  addr=$(setting PRIMARY_ADDR primary_addr "")
  if [ -z "$addr" ]; then row FAIL address "primary_addr is not set — run: make primary-init"
  elif have ip && ! ip -o -4 addr show | awk '{print $4}' | grep "^$addr/" >/dev/null; then
    row FAIL address "$addr is not an address of this machine (now: $(detect_addr))"
  else row ok address "$addr"; fi
  if have k3s || [ -e /etc/rancher/k3s ]; then
    if grep -qs "$MARKER" "$K3S_CONFIG"; then k3s=ours; row ok k3s "installed by this tool ($(k3s --version 2>/dev/null | awk 'NR==1 {print $3}'))"
    else k3s=foreign; row FAIL k3s "a k3s this tool did not install is present; cluster-init will not touch it"; fi
  else k3s=none; row ok k3s "not installed yet"; fi
  if [ "$k3s" = none ] && [ "$os" = Linux ]; then
    busy=$( (ss -Hltnu 2>/dev/null || true) | awk '{n=split($5,a,":"); p=a[n]; if (p==6443||p==8472||p==10250) s=s p " "} END {print s}')
    if [ -z "$busy" ]; then row ok ports "6443, 8472, 10250 are free"; else row FAIL ports "in use: $busy"; fi
    hits=$(cidr_hits "$( (ip -o -4 addr show 2>/dev/null || true) | awk '{s=s $4 ","} END {print s}')")
    if [ -z "$hits" ]; then row ok address-ranges "no overlap with the pod and service ranges"
    else row FAIL address-ranges "this machine has addresses inside them: $hits— set cluster_cidr / service_cidr"; fi
  fi

  [ "$FAILED" = 0 ] || die "this machine is not ready; fix the FAIL rows above"
  if [ "$k3s" = ours ]; then say "ready. A cluster was set up on this machine: make cluster-status"
  else say "ready. Next: make node-add / node-enroll, then make cluster-init"; fi
}

# ---------------------------------------------------------------- the command on PATH

# Where a project looks: the command on PATH, and a file that says where it is without running it.
cli_paths() {
  CLI_BIN=${BIN_DIR:-$HOME/.local/bin}/primary-facilitator
  CLI_ALIAS=${BIN_DIR:-$HOME/.local/bin}/pf
  CLI_ENDPOINT=${XDG_CONFIG_HOME:-$HOME/.config}/primary-facilitator/endpoint.json
}

cmd_primary_install_cli() {
  local link
  cli_paths
  if dry; then plan @local "ln -s $ROOT/bin/primary-facilitator $CLI_BIN; ln -s $CLI_BIN $CLI_ALIAS; write $CLI_ENDPOINT"; return; fi
  for link in "$CLI_BIN" "$CLI_ALIAS"; do
    if [ -e "$link" ] || [ -L "$link" ]; then
      case $(readlink "$link" 2>/dev/null || true) in
        "$ROOT"/bin/*) ;;
        *) die "$link exists and is not this installation's; remove it first" ;;
      esac
    fi
  done
  mkdir -p "${CLI_BIN%/*}" "${CLI_ENDPOINT%/*}"
  ln -sfn "$ROOT/bin/primary-facilitator" "$CLI_BIN"
  ln -sfn "$ROOT/bin/primary-facilitator" "$CLI_ALIAS"   # the short alias, for typing
  printf '{\n "command": "%s",\n "root": "%s",\n "contract": %s,\n "version": "%s"\n}\n' \
    "$CLI_BIN" "$ROOT" "$(sed -n 's/^CONTRACT = //p' "$ROOT/bin/primary-facilitator")" "$(cat "$ROOT/VERSION")" >"$CLI_ENDPOINT"
  say "installed $CLI_BIN (alias: ${CLI_ALIAS##*/}) -> $ROOT/bin/primary-facilitator; discovery file $CLI_ENDPOINT"
  case ":$PATH:" in *":${CLI_BIN%/*}:"*) ;; *) warn "${CLI_BIN%/*} is not on PATH; add it so projects can find the command" ;; esac
}

cmd_primary_uninstall_cli() {
  local link
  cli_paths
  if dry; then plan @local "rm $CLI_BIN $CLI_ALIAS $CLI_ENDPOINT"; return; fi
  for link in "$CLI_BIN" "$CLI_ALIAS"; do
    case $(readlink "$link" 2>/dev/null || true) in "$ROOT"/bin/*) rm -f "$link" ;; esac
  done
  rm -f "$CLI_ENDPOINT"
  say "removed the command links and the discovery file"
}

# ---------------------------------------------------------------- primary-backup

# One archive of the local configuration: the fleet key, the cluster credentials, the profiles
# and the secrets. Losing config/local/ means enrolling every machine again.
cmd_primary_backup() {
  local to=${TO:-} file
  [ -n "$to" ] || die "usage: make primary-backup TO=<directory outside this repository>"
  [ -d "$LOCAL" ] || die "nothing to back up: $LOCAL does not exist"
  case $(cd "$to" 2>/dev/null && pwd -P) in
    "") die "TO=$to is not a directory" ;;
    "$ROOT" | "$ROOT"/*) die "TO must be outside this repository, where the archive could be committed by mistake" ;;
  esac
  file=$(cd "$to" && pwd -P)/primary-facilitator-local-$(date +%Y%m%d-%H%M%S).tar.gz
  if dry; then plan @local "tar -czf $file -C ${LOCAL%/*} ${LOCAL##*/}   (without the installer cache and run logs; mode 600)"; return; fi
  (umask 077 && tar -czf "$file" -C "${LOCAL%/*}" --exclude="${LOCAL##*/}/state/runs" \
    --exclude="${LOCAL##*/}/state/k3s-install.sh" --exclude="${LOCAL##*/}/state/profiles" "${LOCAL##*/}")
  say "wrote $file ($(du -h "$file" | cut -f1))"
  say "It holds the SSH key that logs in to every enrolled machine, the cluster's admin credentials and"
  say "any project secrets: keep it as you would keep those. To restore: tar -xzf <file> -C ${LOCAL%/*}"
}

# The other half of primary-backup: put an archive's configuration in place on this machine.
# On another machine than the one it came from, what belongs to the old cluster is left out:
# a cluster is formed anew here (cluster-init, cluster-join), the configuration is what moves.
cmd_primary_restore() {
  local from=${FROM:-} top drop=''
  [ -n "$from" ] && [ -f "$from" ] || die "usage: make primary-restore FROM=<an archive written by primary-backup> [SAME_MACHINE=1] [FORCE=1]"
  top=$(tar -tzf "$from" 2>/dev/null | awk -F/ 'NR == 1 { print $1 }')
  [ "$top" = "${LOCAL##*/}" ] || die "$from is not an archive of primary-backup (it does not start with ${LOCAL##*/}/)"
  if [ "${SAME_MACHINE:-0}" != 1 ]; then
    for part in kubeconfig primary k3s-version ensured images sources; do drop="$drop --exclude=${LOCAL##*/}/state/$part"; done
  fi
  if dry; then
    if [ -n "$drop" ]; then plan @local "tar -xzf $from -C ${LOCAL%/*}   (without the credentials, address and prepared projects of the old cluster)"
    else plan @local "tar -xzf $from -C ${LOCAL%/*}"; fi
    return
  fi
  if [ -f "$CONF" ] && [ "${FORCE:-0}" != 1 ]; then die "$CONF exists: this machine already has a configuration. FORCE=1 writes the archive over it"; fi
  mkdir -p "${LOCAL%/*}"
  # shellcheck disable=SC2086
  (umask 077 && tar -xzf "$from" -C "${LOCAL%/*}" $drop)
  chmod 700 "$LOCAL" "$SSH_DIR" 2>/dev/null || true
  write_ssh_config
  say "restored $LOCAL from $from"
  if [ "${SAME_MACHINE:-0}" = 1 ]; then say "Next: make primary-check, make cluster-status"
  else
    say "The machines, the fleet key, the profiles, the secrets and the pipelines are here. The old cluster is not:"
    say "Next: make primary-init, make primary-check, make node-check, make cluster-init, make cluster-join,"
    say "      make cluster-registry, make primary-install-cli   (docs/runbooks/08-operator-machines.md)"
  fi
}

case ${1:-} in
  init) cmd_primary_init ;;
  backup) cmd_primary_backup ;;
  restore) cmd_primary_restore ;;
  install-cli) cmd_primary_install_cli ;;
  uninstall-cli) cmd_primary_uninstall_cli ;;
  check) cmd_primary_check ;;
  *) die "usage: $0 init|check|backup|restore|install-cli|uninstall-cli" ;;
esac
