# shellcheck shell=bash
# shellcheck disable=SC2034,SC2153
# Shared by the scripts that act on one registered project. Sourced after lib/common.sh.

PROJECTS=$LOCAL/projects
SECRETS=$LOCAL/secrets
PROFILE_EXAMPLE=$ROOT/config/project.example.conf
PROJECT=${PROJECT:-}
PROFILE=

expand_home() { case $1 in \~/*) printf '%s/%s' "$HOME" "${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }
pget() { conf_get "$1" "$PROFILE"; }

# Sets PROJECT and PROFILE. With one registered project, PROJECT= may be left out.
need_project() {
  local found
  # The command-line interface hands over the profile it resolved (a project's own manifest
  # merged with the local overlay); everything else finds one by name.
  if [ -n "${PRIMARY_FACILITATOR_PROFILE:-}" ]; then
    PROFILE=$PRIMARY_FACILITATOR_PROFILE
    [ -f "$PROFILE" ] || die "no profile $PROFILE"
    PROJECT=$(pget name)
    [ -n "$PROJECT" ] || die "$PROFILE names no project"
    return
  fi
  if [ -z "$PROJECT" ]; then
    found=$(find "$PROJECTS" -maxdepth 1 -name '*.conf' 2>/dev/null | sort || true)
    [ -n "$found" ] || die "no project registered; start with: make project-add NAME=… CHECKOUT=…"
    [ "$(printf '%s\n' "$found" | wc -l)" -eq 1 ] || die "several projects are registered: add PROJECT=<name>"
    PROJECT=$(basename "$found" .conf)
  fi
  PROFILE=$PROJECTS/$PROJECT.conf
  [ -f "$PROFILE" ] || die "no profile $PROFILE; see make project-list"
}

stages() { awk -F'[.= ]' '/^stage\.[a-z0-9-]+\./ { if (!seen[$2]++) print $2 }' "$PROFILE"; }
secret_ids() { awk -F'[.= ]' '/^secret_file\.[A-Za-z0-9_-]+\./ { if (!seen[$2]++) print $2 }' "$PROFILE"; }

to_millicpu() { awk -v v="$1" 'BEGIN { if (v ~ /m$/) print v + 0; else print v * 1000 }'; }
to_mi() {
  awk -v v="$1" 'BEGIN {
    n = v + 0
    if (v ~ /Ki$/) n /= 1024; else if (v ~ /Gi$/) n *= 1024; else if (v ~ /Mi$/) n = n; else if (v ~ /[gG]$/) n *= 954; else if (v ~ /[mM]$/) n *= 0.954; else n /= 1048576
    printf "%d", n }'
}

# stage_sizes STAGE — the sizes a stage can run at, smallest first: label cpus memory.
# A stage with no size.<label> lines has one size, "default", from its own cpus and memory.
stage_sizes() {
  local s=$1 labels label
  labels=$(awk -F'[.= ]' -v s="$s" '$1 == "stage" && $2 == s && $3 == "size" { if (!seen[$4]++) print $4 }' "$PROFILE")
  if [ -z "$labels" ]; then
    printf 'default %s %s\n' "$(pget "stage.$s.cpus")" "$(pget "stage.$s.memory")"
    return
  fi
  printf '%s\n' "$labels" | while read -r label; do
    printf '%s %s %s %s\n' "$(to_mi "$(pget "stage.$s.size.$label.memory")")" "$label" \
      "$(pget "stage.$s.size.$label.cpus")" "$(pget "stage.$s.size.$label.memory")"
  done | sort -n | cut -d' ' -f2-
}

# node_capacity — one line per test node: name allocatable_millicpu allocatable_Mi free_millicpu free_Mi
# (free = allocatable minus what running pods have requested). PRIMARY_FACILITATOR_NODES_FILE replaces the
# cluster with a file of such lines, for tests.
node_capacity() {
  if [ -n "${PRIMARY_FACILITATOR_NODES_FILE:-}" ]; then cat "$PRIMARY_FACILITATOR_NODES_FILE"; return; fi
  [ -f "$KUBECONFIG_FILE" ] || return 0
  kc describe nodes -l "$LABEL/role=test" 2>/dev/null | awk '
    function mcpu(v) { return (v ~ /m$/) ? v + 0 : v * 1000 }
    function mi(v) { n = v + 0; if (v ~ /Ki$/) return n / 1024; if (v ~ /Gi$/) return n * 1024; if (v ~ /Mi$/) return n; return n / 1048576 }
    /^Name:/ { name = $2 }
    /^Allocatable:/ { sec = "a"; next }
    /^Allocated resources:/ { sec = "r"; next }
    /^[A-Z]/ { sec = "" }
    sec == "a" && $1 == "cpu:" { ac = mcpu($2) }
    sec == "a" && $1 == "memory:" { am = mi($2) }
    sec == "r" && $1 == "cpu" { rc = mcpu($2) }
    sec == "r" && $1 == "memory" { printf "%s %d %d %d %d\n", name, ac, am, ac - rc, am - mi($2) }'
}

# nodes_for_run — node_capacity as a run sees it. A run of a pipeline (PRIMARY_FACILITATOR_PIPELINE)
# sees only that pipeline's nodes: its test jobs are kept to them. Any other run sees the nodes
# of a pipeline that is in use as having nothing free: they are closed to it until the pipeline
# is given back.
nodes_for_run() {
  local dir=$LOCAL/pipelines mine=${PRIMARY_FACILITATOR_PIPELINE:-} c held=''
  if [ -n "$mine" ] && [ -f "$dir/$mine.conf" ]; then
    node_capacity | awk -v keep="$(awk '$1 == "node" { printf "%s ", $2 }' "$dir/$mine.conf")" \
      'BEGIN { split(keep, k, " "); for (i in k) w[k[i]] } ($1 in w)'
    return
  fi
  for c in "$dir"/*.claim; do
    [ -d "$c" ] && [ -f "${c%.claim}.conf" ] || continue
    held="$held$(awk '$1 == "node" { printf "%s ", $2 }' "${c%.claim}.conf")"
  done
  node_capacity | awk -v held="$held" 'BEGIN { split(held, k, " "); for (i in k) w[k[i]] } ($1 in w) { $4 = 0; $5 = 0 } { print }'
}

# fits COLUMN_CPU COLUMN_MEM CPUS MEMORY — how many nodes (stdin: node_capacity) have that much.
fits() {
  awk -v cc="$1" -v cm="$2" -v c="$(to_millicpu "$3")" -v m="$(to_mi "$4")" '$cc >= c && $cm >= m { n++ } END { print n + 0 }'
}

