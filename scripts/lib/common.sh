# shellcheck shell=bash
# shellcheck disable=SC2034
# Shared by scripts/node.sh and scripts/cluster.sh. Sourced, not run.
#
# Everything the operator configures is one file, config/local/cluster.conf (gitignored;
# template: config/cluster.example.conf). A variable given on the command line or in the
# environment wins over the file; the file wins over the built-in default.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
LOCAL=${PRIMARY_FACILITATOR_LOCAL_DIR:-$ROOT/config/local}
CONF=$LOCAL/cluster.conf
CONF_EXAMPLE=$ROOT/config/cluster.example.conf
SSH_DIR=$LOCAL/ssh
KEY=$SSH_DIR/id_ed25519
SSH_CONFIG=$SSH_DIR/config
KNOWN=$SSH_DIR/known_hosts
STATE=$LOCAL/state
KUBECONFIG_FILE=$STATE/kubeconfig
INSTALLER=$STATE/k3s-install.sh

MARKER='managed by primary-facilitator'
SUDOERS=/etc/sudoers.d/primary-facilitator
K3S_CONFIG=/etc/rancher/k3s/config.yaml
K3S_TOKEN=/etc/rancher/k3s/primary-facilitator-token
K3S_REGISTRIES=/etc/rancher/k3s/registries.yaml
REGISTRY_NAME=registry.primary-facilitator.internal
REGISTRY_DATA=/var/lib/primary-facilitator
LABEL='primary-facilitator'

say() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
dry() { [ "$DRY_RUN" = 1 ]; }
plan() { printf '[dry-run] %s: %s\n' "$1" "$2"; }

case $LOCAL in *[[:space:]]*) die "the local configuration path must not contain whitespace: $LOCAL" ;; esac

# ---------------------------------------------------------------- configuration file

# conf_get KEY [FILE] — the value of "KEY = value" in the configuration file, or nothing.
conf_get() {
  local file=${2:-$CONF}
  [ -f "$file" ] || return 0
  awk -v k="$1" '
    BEGIN { gsub(/\./, "\\.", k) }
    /^[[:space:]]*#/ { next }
    { line = $0; sub(/[[:space:]]+#.*$/, "", line) }
    match(line, "^[[:space:]]*" k "[[:space:]]*=[[:space:]]*") { v = substr(line, RLENGTH + 1); sub(/[[:space:]]+$/, "", v); print v; exit }' "$file"
}

# setting ENV_NAME KEY DEFAULT — environment, then file, then default.
setting() {
  local env_value=${!1:-} file_value
  if [ -n "$env_value" ]; then printf '%s' "$env_value"; return; fi
  file_value=$(conf_get "$2")
  printf '%s' "${file_value:-$3}"
}

# The Makefile exports the operator's variables under plain names (NAME, SIZE, RUN, DRY_RUN, …).
# They are for these scripts only: handed on, they change what other programs do (ssh-copy-id
# reads DRY_RUN as its own switch; a project's make would see NAME and STAGE). Keep the values,
# stop exporting them.
export -n NAME ADDR SSH_USER ROLE RESERVE_CPU RESERVE_MEM NODE DRY_RUN SUDO_RULE PRIMARY_ADDR \
  PRIMARY_SCHEDULABLE K3S_VERSION K3S_CHANNEL CLUSTER_CIDR SERVICE_CIDR CONFIRM AGENT_CLI CODE_HOST_CLI \
  REGISTRY_PORT IMAGE_CACHE_PORT PRIMARY_MIN_FREE_DISK BIN_DIR TO ON_PRIMARY STAGES IMAGE AS NODES ACCEPT KEEP SHOW LEVEL FAN_WORK_PERCENT FAN_AUTO UNDO NODE_TOOLS NODE_CPU_GOVERNOR PROJECT CHECKOUT REPOSITORY FORCE REF STAGE SIZE PRIORITY \
  FRESH VERDICT_REUSE WAIT RUN RUN_TTL_HOURS CLIENT_KEY MAX_RUNS REQUEST PRIMARY PORT FROM SAME_MACHINE PROMPT DIR MINE REASON REQUEUE STOP_STATE OLDER_THAN 2>/dev/null || true

DRY_RUN=${DRY_RUN:-0}
NODE=${NODE:-}
RESERVE_CPU_DEFAULT=$(setting RESERVE_CPU reserve_cpu 1)
RESERVE_MEM_DEFAULT=$(setting RESERVE_MEM reserve_mem 2Gi)

# conf_set KEY VALUE [FILE] — set "KEY = VALUE" in the configuration file, keeping everything else.
conf_set() {
  local file=${3:-$CONF}
  awk -v k="$1" -v v="$2" '
    BEGIN { re = k; gsub(/\./, "\\.", re) }
    !done && match($0, "^[[:space:]]*" re "[[:space:]]*=") { print k " = " v; done = 1; next }
    { print }
    END { if (!done) print k " = " v }' "$file" >"$file.tmp" && cat "$file.tmp" >"$file" && rm -f "$file.tmp"
}

# Creates the local layout and, if absent, the configuration file from the tracked template.
ensure_local() {
  mkdir -p "$SSH_DIR" "$STATE"
  chmod 700 "$LOCAL" "$SSH_DIR" "$STATE"
  if [ ! -f "$CONF" ]; then
    cp "$CONF_EXAMPLE" "$CONF"
    chmod 600 "$CONF"
    say "created $CONF from the template"
  fi
}

# Creates the fleet key if there is none.
ensure_key() {
  [ ! -f "$KEY" ] || return 0
  if dry; then plan @local "ssh-keygen -t ed25519 -N '' -C $LABEL-fleet -f $KEY"; return; fi
  ensure_local
  ssh-keygen -q -t ed25519 -N '' -C "$LABEL-fleet" -f "$KEY"
  say "created fleet key $KEY"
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

# ---------------------------------------------------------------- reporting and cluster access

# A check table: one row per check. FAIL (and MISS) rows make the command exit non-zero.
FAILED=0
row() { # STATUS CHECK DETAIL
  case $1 in FAIL | MISS) FAILED=1 ;; esac
  printf '%-5s %-18s %s\n' "$1" "$2" "$3"
}
have() { command -v "$1" >/dev/null 2>&1; }

# client_of — the primary this machine is a client of, or nothing (make client-init).
client_of() {
  local file=${PRIMARY_FACILITATOR_ENDPOINT:-${XDG_CONFIG_HOME:-$HOME/.config}/primary-facilitator/endpoint.json}
  [ -f "$file" ] || return 0
  sed -n 's/.*"remote": *"\([^"]*\)".*/\1/p' "$file" | head -n 1
}

kc() {
  if [ ! -f "$KUBECONFIG_FILE" ]; then
    # An operator machine holds no cluster credentials: work for the cluster goes to the primary.
    local served_by
    served_by=$(client_of)
    [ -z "$served_by" ] || die "this machine is a client of the primary at $served_by and holds no cluster of its own: run this command on the primary; from a project here use primary-facilitator discover | capacity | run | status | queue | logs | cancel | stop | wait | pipeline | benchmark | stack, which are passed to it"
    die "no kubeconfig at $KUBECONFIG_FILE; run make cluster-init"
  fi
  if command -v kubectl >/dev/null; then kubectl --kubeconfig "$KUBECONFIG_FILE" "$@"
  else k3s kubectl --kubeconfig "$KUBECONFIG_FILE" "$@"; fi
}

registry_port() {
  local port
  port=$(setting REGISTRY_PORT registry_port 5000)
  [[ $port =~ ^[0-9]+$ ]] || die "registry_port must be a number: $port"
  printf '%s' "$port"
}

# address_lost — prints the address the cluster was formed on when this machine no longer has
# it (cable unplugged, another network). Nothing is printed when all is well or nothing is formed.
address_lost() {
  local addr
  addr=$(cat "$STATE/primary" 2>/dev/null || true)
  [ -n "$addr" ] && have ip || return 0
  ip -o -4 addr show | awk '{print $4}' | grep -q "^$addr/" || printf '%s' "$addr"
}

# overlay_lost — prints how many nodes this machine has no route to on the cluster's own network.
# The kernel drops those routes when the network interface they use goes down, and k3s does not
# put them back until it is restarted; pods on other nodes then cannot reach pods here (the
# cluster's name service among them). Prints nothing when all is well.
overlay_lost() {
  have ip && ip link show flannel.1 >/dev/null 2>&1 || return 0
  local others routes
  others=$(kc get nodes --no-headers 2>/dev/null | awk '$2 ~ /^Ready/' | wc -l)
  routes=$(ip route show dev flannel.1 2>/dev/null | wc -l)
  [ "$others" -le 1 ] || [ "$routes" -ge $((others - 1)) ] || printf '%s' "$((others - 1 - routes))"
}

# fans_for_work / fans_after_work — with fan_auto = 1, raise the fans of the lab machines before
# cluster work starts and put them back when no run is left. Never fatal: cooling is a courtesy.
fans_for_work() {
  [ "$(setting FAN_AUTO fan_auto 0)" = 1 ] && [ -z "${PRIMARY_FACILITATOR_FANS_HELD:-}" ] && ! dry || return 0
  export PRIMARY_FACILITATOR_FANS_HELD=1
  FANS_RAISED=1
  LEVEL=work QUIET=1 NODE='' "$ROOT/scripts/node.sh" fan >/dev/null 2>&1 || true
  say "fans raised on the lab machines for this run"
}
fans_after_work() {
  [ "${FANS_RAISED:-0}" = 1 ] || return 0
  # Another run may still be working: leave the fans up for it.
  local active
  active=$(kc get jobs -A -l "$LABEL/part=run" -o jsonpath='{range .items[?(@.status.active)]}x{end}' 2>/dev/null || true)
  [ -z "$active" ] || return 0
  LEVEL=idle QUIET=1 NODE='' "$ROOT/scripts/node.sh" fan >/dev/null 2>&1 || true
}

# image_cache_port — the port of the cache of the public image registry; empty when it is off.
image_cache_port() {
  local port
  port=$(setting IMAGE_CACHE_PORT image_cache_port '')
  [ -n "$port" ] || return 0
  [[ $port =~ ^[0-9]+$ ]] || die "image_cache_port must be a number: $port"
  [ "$port" != "$(registry_port)" ] || die "image_cache_port must differ from registry_port ($port)"
  printf '%s' "$port"
}

# ---------------------------------------------------------------- transport

node_ssh() { ssh -F "$SSH_CONFIG" "$@"; }

# run_at NODE CMD — run CMD on a node, or on this machine for @local. Stdin is passed through.
run_at() {
  local node=$1; shift
  if [ "$node" = @local ]; then sh -c "$*"; else node_ssh "$node" "$*"; fi
}

# on NODE CMD — like run_at, but only prints under DRY_RUN.
on() {
  local node=$1; shift
  if dry; then plan "$node" "$*"; else run_at "$node" "$*"; fi
}

# put NODE PATH MODE [secret] — stdin becomes a root-owned file there.
put() {
  local node=$1 path=$2 mode=$3 secret=${4:-}
  local cmd="sudo -n sh -c 'install -d -m 0755 ${path%/*} && umask 077 && cat > $path && chmod $mode $path'"
  if dry; then
    plan "$node" "$cmd"
    if [ -n "$secret" ]; then cat >/dev/null; say "    | <secret, sent on stdin>"; else sed 's/^/    | /'; fi
  else
    run_at "$node" "$cmd"
  fi
}

# ---------------------------------------------------------------- nodes

# Prints selected nodes as: name addr user role reserve_cpu reserve_mem
# A node is one line of the configuration file: node <name> <address> <user> [role [cpu [mem]]]
nodes_selected() {
  [ -f "$CONF" ] || die "no configuration yet; start with: make node-add NAME=… ADDR=… SSH_USER=…"
  local sel
  sel=$(awk -v want="$NODE" -v c="$RESERVE_CPU_DEFAULT" -v m="$RESERVE_MEM_DEFAULT" '
    $1 == "node" && (want == "" || $2 == want) { print $2, $3, $4, ($5 ? $5 : "agent"), ($6 ? $6 : c), ($7 ? $7 : m) }' "$CONF")
  [ -n "$sel" ] || die "no matching node in $CONF${NODE:+: $NODE}"
  printf '%s\n' "$sel"
}

write_ssh_config() {
  {
    say "# Generated by scripts/node.sh from $CONF. Do not edit."
    awk -v key="$KEY" -v known="$KNOWN" '
      $1 == "node" {
        printf "\nHost %s\n  HostName %s\n  User %s\n  IdentityFile %s\n  IdentitiesOnly yes\n", $2, $3, $4, key
        printf "  UserKnownHostsFile %s\n  StrictHostKeyChecking yes\n  BatchMode yes\n  ConnectTimeout 10\n", known }' "$CONF"
  } >"$SSH_CONFIG"
}

have_cluster() { [ -f "$KUBECONFIG_FILE" ] && kc get nodes >/dev/null 2>&1; }

# What node-poweroff and node-reboot leave on a node they take out of scheduling: that it was
# them, and which boot of the machine they ended.
POWER_NOTE=$LABEL/power
POWER_BOOT=$LABEL/power-boot

# resume_returned — put back into scheduling each machine that node-poweroff or node-reboot took
# out and that has started again since: Ready, and on another boot than the one that was ended.
# One still going down is on the old boot, and one an operator holds back by hand carries no note:
# both are left alone (met: two machines switched on again, not resumed, and a run that waited 72
# minutes for them). auto_resume = 0 leaves it to node-resume. Never fails its caller.
resume_returned() {
  local name
  ! dry && [ -f "$KUBECONFIG_FILE" ] && [ "$(setting AUTO_RESUME auto_resume 1)" = 1 ] || return 0
  { kc --request-timeout=5s get nodes -o jsonpath='{range .items[*]}{.metadata.name}|{.spec.unschedulable}|{.metadata.annotations.primary-facilitator/power-boot}|{.status.nodeInfo.bootID}|{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' 2>/dev/null || true; } |
    awk -F'|' 'NF == 5 && $2 == "true" && $3 != "" && $4 != "" && $3 != $4 && $5 == "True" { print $1 }' |
    while read -r name; do
      kc uncordon "$name" </dev/null >/dev/null 2>&1 || continue
      kc annotate "node/$name" "$POWER_NOTE-" "$POWER_BOOT-" </dev/null >/dev/null 2>&1 || true
      say "$name: switched on again; back in scheduling (auto_resume)" >&2
    done
}

# Refuses while test runs are executing on a target, unless FORCE=1: powering a machine off
# under a run loses it.
refuse_running_runs() { # TARGETS
  local busy
  have_cluster || return 0
  busy=$(kc get pods -A -l "$LABEL/part=run" --field-selector=status.phase=Running \
    -o jsonpath='{range .items[*]}{.spec.nodeName} {.metadata.labels.primary-facilitator/run}{"\n"}{end}' 2>/dev/null |
    awk -v t=" $(printf '%s' "$1" | tr '\n' ' ') " 'index(t, " " $1 " ") { printf "  %s on %s\n", $2, $1 }')
  [ -z "$busy" ] || [ "${FORCE:-0}" = 1 ] ||
    die "test runs are executing on these machines; wait, cancel them (make test-cancel), or add FORCE=1:
$busy"
}

need_node() { [ -n "$NODE" ] || die "this command acts on one node: add NODE=<name>"; }

confirm() { # QUESTION
  [ "${CONFIRM:-}" = yes ] && return
  dry && return
  local a
  printf '%s [type yes] ' "$1" >/dev/tty
  read -r a </dev/tty
  [ "$a" = yes ] || die "cancelled"
}

