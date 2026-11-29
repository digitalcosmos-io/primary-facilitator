#!/usr/bin/env bash
# Register a project with the facilitator, check it against the project contract, and prepare
# the cluster for it. Normally run through `make` (see `make help`).
# Design: docs/implementation-plan.md, stage 5; the contract: docs/project-contract.md.
# shellcheck disable=SC2015  # "test && row ok … || row MISS …": row never fails
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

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

# ---------------------------------------------------------------- project-add / project-list

cmd_project_add() {
  local name=${NAME:-} checkout=${CHECKOUT:-} repo=${REPOSITORY:-} branch='' abs
  [ -n "$name" ] || die "usage: make project-add NAME=example-project [CHECKOUT=~/src/example-project] [REPOSITORY=…]"
  [[ $name =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "NAME must be lowercase letters, digits and '-': $name"
  PROFILE=$PROJECTS/$name.conf
  [ ! -f "$PROFILE" ] || die "$PROFILE already exists; edit it, or remove it first"
  if [ -n "$checkout" ]; then
    abs=$(expand_home "$checkout")
    git -C "$abs" rev-parse --git-dir >/dev/null 2>&1 || die "CHECKOUT is not a git checkout: $abs"
    [ -n "$repo" ] || repo=$(git -C "$abs" remote get-url origin 2>/dev/null || true)
    branch=$(git -C "$abs" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||' || true)
  fi
  if dry; then plan @local "create $PROFILE from $PROFILE_EXAMPLE (name $name${checkout:+, checkout $checkout})"; return; fi
  ensure_local
  mkdir -p "$PROJECTS" "$SECRETS/$name"
  chmod 700 "$PROJECTS" "$SECRETS" "$SECRETS/$name"
  cp "$PROFILE_EXAMPLE" "$PROFILE"
  chmod 600 "$PROFILE"
  conf_set name "$name" "$PROFILE"
  [ -z "$checkout" ] || conf_set checkout "$checkout" "$PROFILE"
  [ -z "$repo" ] || conf_set repository "$repo" "$PROFILE"
  [ -z "$branch" ] || conf_set branch "$branch" "$PROFILE"
  say "created $PROFILE — every line below 'required by the contract' is still the template's."
  say "Edit it for this project, then: make project-check PROJECT=$name"
}

cmd_project_list() {
  local f
  printf '%-22s %-10s %s\n' PROJECT STAGES CHECKOUT
  for f in "$PROJECTS"/*.conf; do
    [ -f "$f" ] || continue
    PROFILE=$f
    printf '%-22s %-10s %s\n' "$(basename "$f" .conf)" "$(stages | wc -l | awk '{print $1}')" "$(pget checkout)"
  done
}

# ---------------------------------------------------------------- project-check

# resolves CHECKOUT COMMAND — can the first word of the command be found: a make target that
# exists (make -n, which runs nothing), a file in the checkout, or a program on PATH.
resolves() {
  local dir=$1 first rest
  first=${2%% *}
  rest=${2#"$first"}
  if [ "$first" = make ]; then
    # shellcheck disable=SC2086
    make -C "$dir" -n $rest >/dev/null 2>&1
  else
    [ -x "$dir/$first" ] || command -v "$first" >/dev/null 2>&1
  fi
}

# A slash command is provided when the checkout carries a command or skill of that name.
prompt_exists() {
  local dir=$1 name
  case $2 in /*) ;; *) return 0 ;; esac
  name=${2#/}
  name=${name%% *}
  [ -f "$dir/.claude/commands/$name.md" ] || [ -d "$dir/.claude/skills/$name" ]
}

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
# (free = allocatable minus what running pods have requested). PF_NODES_FILE replaces the
# cluster with a file of such lines, for tests.
node_capacity() {
  if [ -n "${PF_NODES_FILE:-}" ]; then cat "$PF_NODES_FILE"; return; fi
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

# fits COLUMN_CPU COLUMN_MEM CPUS MEMORY — how many nodes (stdin: node_capacity) have that much.
fits() {
  awk -v cc="$1" -v cm="$2" -v c="$(to_millicpu "$3")" -v m="$(to_mi "$4")" '$cc >= c && $cm >= m { n++ } END { print n + 0 }'
}

# check_command STATE_IF_MISSING LABEL KEY — a command the contract asks for.
check_command() {
  local value
  value=$(pget "$3")
  if [ -z "$value" ]; then row "$1" "$2" "not declared ($3)"
  elif [ ! -d "$CHECKOUT_DIR" ]; then row decl "$2" "$value (checkout not available to verify)"
  elif resolves "$CHECKOUT_DIR" "$value"; then row ok "$2" "$value"
  else row "$1" "$2" "$value — cannot be found in the checkout"; fi
}

# check_prompt STATE_IF_MISSING LABEL KEY — a prompt the contract asks for.
check_prompt() {
  local value
  value=$(pget "$3")
  if [ -z "$value" ]; then row "$1" "$2" "not declared ($3)"
  elif [ -d "$CHECKOUT_DIR" ] && ! prompt_exists "$CHECKOUT_DIR" "$value"; then row "$1" "$2" "$value — no such command or skill in the checkout"
  else row ok "$2" "$value"; fi
}

cmd_project_check() {
  local value s cpus mem need fits total nodes id src tgt sizes detail _l n_stages=0
  need_project
  if dry; then plan @local "read-only: compare $PROFILE and its checkout with docs/project-contract.md"; return; fi
  CHECKOUT_DIR=$(expand_home "$(pget checkout)")
  printf '%-5s %-18s %s\n' STATE CHECK DETAIL
  say "# ok = verified here · decl = declared, cannot be verified here · gap = missing, falls back to typing · MISS = required"

  say "# profile and checkout"
  [ "$(pget name)" = "$PROJECT" ] && row ok name "$PROJECT" || row MISS name "the profile says '$(pget name)', its file is $PROJECT.conf"
  if git -C "$CHECKOUT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    row ok checkout "$CHECKOUT_DIR"
    value=$(git -C "$CHECKOUT_DIR" remote get-url origin 2>/dev/null || true)
    [ "$value" = "$(pget repository)" ] && row ok repository "matches the checkout's origin" ||
      row warn repository "profile and the checkout's origin differ"
    git -C "$CHECKOUT_DIR" rev-parse -q --verify "refs/remotes/origin/$(pget branch)" >/dev/null &&
      row ok branch "$(pget branch)" || row warn branch "origin/$(pget branch) not found in the checkout"
  else
    row MISS checkout "not a git checkout: ${CHECKOUT_DIR:-<empty>}"
  fi

  say "# required by the contract"
  case $(pget claims) in
    code-host) row decl claiming "on the code host, visible to every session" ;;
    *) row MISS claiming "claims = $(pget claims): two sessions could take the same item" ;;
  esac
  check_prompt MISS loop-prompt loop_prompt
  check_command MISS doctor doctor
  [ -n "$(pget permission_mode)" ] && row decl permission-mode "$(pget permission_mode)" || row MISS permission-mode "not declared"
  check_command warn setup setup

  say "# organised delegation"
  check_prompt gap directed-prompt directed_prompt
  check_prompt gap land-prompt land_prompt
  check_prompt gap drain-prompt drain_prompt
  check_command gap backlog-list backlog_list
  check_command gap held-map held_map
  [ -n "$(pget item_declares)" ] && row decl item-declares "$(pget item_declares)" || row gap item-declares "items do not say where they write: run one at a time"

  say "# pipeline"
  nodes=$(node_capacity)
  total=$(printf '%s' "$nodes" | grep -c . || true)
  for s in $(stages); do
    n_stages=$((n_stages + 1))
    value=$(pget "stage.$s.command")
    sizes=$(stage_sizes "$s")
    if [ -z "$value" ] || [ -z "$sizes" ] || printf '%s\n' "$sizes" | grep -qE ' (0|) | (0|)$'; then
      row MISS "stage:$s" "needs a command, and cpus and memory (or size.<label>.cpus and .memory)"; continue
    fi
    for need in $(pget "stage.$s.needs"); do
      stages | grep -qx "$need" || row MISS "stage:$s" "needs '$need', which is not a stage"
    done
    if [ -d "$CHECKOUT_DIR" ] && ! resolves "$CHECKOUT_DIR" "$value"; then row MISS "stage:$s" "$value — cannot be found in the checkout"; continue; fi
    detail=$(printf '%s\n' "$sizes" | awk '{ printf "%s%s=%s/%s", (NR > 1 ? ", " : ""), $1, $2, $3 }')
    if [ "$total" -gt 0 ]; then
      read -r _l cpus mem <<<"$(printf '%s\n' "$sizes" | head -n 1)"
      fits=$(printf '%s\n' "$nodes" | fits 2 3 "$cpus" "$mem")
      if [ "$fits" = 0 ]; then row MISS "stage:$s" "$value — its smallest size ($cpus CPU / $mem) fits on no node"
      elif [ "$fits" -lt "$total" ]; then row warn "stage:$s" "$value — $detail; the smallest fits on $fits of $total nodes"
      else row ok "stage:$s" "$value — $detail; the smallest fits on every node"; fi
    else
      row ok "stage:$s" "$value — $detail (no cluster to size against)"
    fi
  done
  [ "$n_stages" -gt 0 ] || row MISS pipeline "no stage declared: nothing can be verified on the cluster"

  say "# secrets (names only)"
  for id in $(secret_ids); do
    src=$(pget "secret_file.$id.source") tgt=$(pget "secret_file.$id.target")
    if [ -z "$src" ] || [ -z "$tgt" ]; then row MISS "secret:$id" "needs source and target"
    elif [ ! -f "$SECRETS/$PROJECT/$src" ]; then row MISS "secret:$id" "$SECRETS/$PROJECT/$src does not exist"
    elif [ -d "$CHECKOUT_DIR" ] && ! git -C "$CHECKOUT_DIR" check-ignore -q "$tgt"; then row warn "secret:$id" "target $tgt is not gitignored in the project"
    else row ok "secret:$id" "$src -> $tgt"; fi
  done
  [ ! -f "$SECRETS/$PROJECT/env" ] || row ok secret:env "environment file present"

  [ "$FAILED" = 0 ] || die "$PROJECT does not meet the contract yet; fix the MISS rows above"
  say "$PROJECT meets the required part of the contract. Next: make project-sync PROJECT=$PROJECT"
}

# ---------------------------------------------------------------- project-capacity

# For every stage and size: on how many nodes it fits right now, how many runs of it the cluster
# could hold at once, and which size a run submitted now would get — the largest that fits a
# node's free capacity, else the smallest, queued.
cmd_project_capacity() {
  local nodes s sizes label cpus mem now ever runs choice chosen
  need_project
  if dry; then plan @local "read-only: free CPU and memory per test node against the sizes in $PROFILE"; return; fi
  nodes=$(node_capacity)
  [ -n "$nodes" ] || die "no cluster to measure; run make cluster-init and make cluster-join first"
  printf '%-16s %10s %10s %10s %10s\n' NODE ALLOC_CPU ALLOC_MEM FREE_CPU FREE_MEM
  printf '%s\n' "$nodes" | awk '{ printf "%-16s %9.1f %8.1fGi %9.1f %8.1fGi\n", $1, $2/1000, $3/1024, $4/1000, $5/1024 }'
  say
  printf '%-16s %-9s %6s %8s %9s %9s  %s\n' STAGE SIZE CPUS MEMORY FITS_NOW AT_ONCE NOTE
  for s in $(stages); do
    sizes=$(stage_sizes "$s")
    chosen=$(printf '%s\n' "$sizes" | while read -r label cpus mem; do
      [ "$(printf '%s\n' "$nodes" | fits 4 5 "$cpus" "$mem")" -gt 0 ] && echo "$label" || true
    done | tail -n 1)
    printf '%s\n' "$sizes" | while read -r label cpus mem; do
      now=$(printf '%s\n' "$nodes" | fits 4 5 "$cpus" "$mem")
      ever=$(printf '%s\n' "$nodes" | fits 2 3 "$cpus" "$mem")
      runs=$(printf '%s\n' "$nodes" | awk -v c="$(to_millicpu "$cpus")" -v m="$(to_mi "$mem")" \
        '{ a = int($4 / c); b = int($5 / m); n += (a < b ? a : b) } END { print n + 0 }')
      choice=''
      if [ "$ever" = 0 ]; then choice='fits on no node, ever'
      elif [ "$label" = "$chosen" ]; then choice='<- a run submitted now gets this'
      elif [ -z "$chosen" ] && [ "$label" = "$(printf '%s\n' "$sizes" | head -n 1 | cut -d' ' -f1)" ]; then choice='<- would queue at this size'; fi
      printf '%-16s %-9s %6s %8s %6s/%-2s %9s  %s\n' "$s" "$label" "$cpus" "$mem" "$now" "$(printf '%s\n' "$nodes" | grep -c .)" "$runs" "$choice"
    done
  done
}

# ---------------------------------------------------------------- project-sync

cmd_project_sync() {
  local ns id src args=() qc qm
  need_project
  ns=pf-$PROJECT
  qc=$(pget quota_cpus) qm=$(pget quota_memory)
  manifest() {
    cat <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: $ns
  labels: {$LABEL/part: project, $LABEL/project: "$PROJECT"}
---
# A quota on requests makes a pod without CPU and memory requests impossible to create here,
# which is what lets the scheduler count capacity honestly.
apiVersion: v1
kind: ResourceQuota
metadata:
  name: runs
  namespace: $ns
  labels: {$LABEL/part: project, $LABEL/project: "$PROJECT"}
spec:
  hard:
    requests.cpu: "${qc:-1000}"
    requests.memory: "${qm:-4000Gi}"
YAML
  }
  for id in $(secret_ids); do
    src=$SECRETS/$PROJECT/$(pget "secret_file.$id.source")
    [ -f "$src" ] || die "secret file missing: $src (make project-check)"
    args+=("--from-file=$id=$src")
  done
  if dry; then
    plan @local "kubectl apply   (namespace $ns, quota cpu ${qc:-unbounded}, memory ${qm:-unbounded})"
    [ "${#args[@]}" = 0 ] || plan @local "secret $ns/files <- $(secret_ids | tr '\n' ' ')(file contents read by kubectl, never printed)"
    [ ! -f "$SECRETS/$PROJECT/env" ] || plan @local "secret $ns/env <- $SECRETS/$PROJECT/env"
    return
  fi
  manifest | kc apply -f -
  if [ "${#args[@]}" -gt 0 ]; then
    kc -n "$ns" create secret generic files "${args[@]}" --dry-run=client -o yaml | kc apply -f - >/dev/null
    say "secret $ns/files: $(secret_ids | tr '\n' ' ')"
  fi
  if [ -f "$SECRETS/$PROJECT/env" ]; then
    kc -n "$ns" create secret generic env --from-env-file="$SECRETS/$PROJECT/env" --dry-run=client -o yaml | kc apply -f - >/dev/null
    say "secret $ns/env: loaded"
  fi
  say "$PROJECT is ready on the cluster in namespace $ns"
}

case ${1:-} in
  add) cmd_project_add ;;
  list) cmd_project_list ;;
  check) cmd_project_check ;;
  capacity) cmd_project_capacity ;;
  sync) cmd_project_sync ;;
  *) die "usage: $0 add|list|check|capacity|sync" ;;
esac
