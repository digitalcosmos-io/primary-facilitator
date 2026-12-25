#!/usr/bin/env bash
# Register a project with the facilitator, check it against the project contract, and prepare
# the cluster for it. Normally run through `make` (see `make help`).
# Design: docs/implementation-plan.md, stage 5; the contract: docs/project-contract.md.
# shellcheck disable=SC2015  # "test && row ok … || row MISS …": row never fails
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# shellcheck source=scripts/lib/project.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/project.sh"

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

# resolves CHECKOUT COMMAND — can the first word of the command, after any NAME=value, be found: a make target that
# exists (make -n, which runs nothing), a file in the checkout, or a program on PATH.
resolves() {
  local dir=$1 cmd=$2 first rest
  # Leading NAME=value assignments set the environment; the command is the word after them.
  while [[ $cmd =~ ^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+(.*)$ ]]; do
    cmd=${BASH_REMATCH[1]}
  done
  first=${cmd%% *}
  rest=${cmd#"$first"}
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

  value=$(awk -F'[ =]' '/^[a-z_]+ *=/ { print $1 }' "$PROFILE_EXAMPLE" | while read -r s; do
    grep -qE "^$s *=" "$PROFILE" || printf '%s ' "$s"
  done)
  [ -z "$value" ] || row warn profile-keys "not in this profile (written from an older template?), defaults apply: $value"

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
    if [ -z "$value" ] || [ -z "$sizes" ] || printf '%s\n' "$sizes" | grep -E ' (0|) | (0|)$' >/dev/null; then
      row MISS "stage:$s" "needs a command, and cpus and memory (or size.<label>.cpus and .memory)"; continue
    fi
    for need in $(pget "stage.$s.needs"); do
      stages | grep -x "$need" >/dev/null || row MISS "stage:$s" "needs '$need', which is not a stage"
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
    elif ! secret_source_ok "$src"; then row MISS "secret:$id" "source must name a file under $SECRETS/$PROJECT/, not '$src'"
    elif [ ! -f "$SECRETS/$PROJECT/$src" ]; then row MISS "secret:$id" "$SECRETS/$PROJECT/$src does not exist"
    elif [ -d "$CHECKOUT_DIR" ] && ! git -C "$CHECKOUT_DIR" check-ignore -q "$tgt"; then row warn "secret:$id" "target $tgt is not gitignored in the project"
    else row ok "secret:$id" "$src -> $tgt, for $(if [ -n "$(pget "secret_file.$id.stages")" ]; then printf 'stage(s) %s' "$(pget "secret_file.$id.stages")"; else printf 'every stage'; fi)"; fi
  done
  [ ! -f "$SECRETS/$PROJECT/env" ] || row ok secret:env "environment file present"
  [ ! -f "$SECRETS/$PROJECT/pipeline.env" ] || row ok secret:pipeline.env "environment file for the services of a pipeline stack present"
  for id in $(awk -F'[.= ]' '/^pipeline_secret_file\.[A-Za-z0-9_-]+\.source/ { if (!seen[$2]++) print $2 }' "$PROFILE"); do
    src=$(pget "pipeline_secret_file.$id.source")
    if [ -z "$src" ] || [ ! -f "$SECRETS/$PROJECT/$src" ]; then row MISS "stack-secret:$id" "$SECRETS/$PROJECT/$src does not exist"
    else row ok "stack-secret:$id" "$src, for the services of a pipeline stack"; fi
  done

  [ "$FAILED" = 0 ] || die "$PROJECT does not meet the contract yet; fix the MISS rows above"
  say "$PROJECT meets the required part of the contract. Next: make project-sync PROJECT=$PROJECT"
}

# ---------------------------------------------------------------- project-capacity

# For every stage and size: on how many nodes it fits right now, how many runs of it the cluster
# could hold at once, and which size a run submitted now would get — the largest that fits a
# node's free capacity, else the smallest, queued.
cmd_project_capacity() {
  local all nodes primary s sizes label cpus mem now ever runs choice chosen node why
  need_project
  if dry; then plan @local "read-only: free CPU and memory per test node against the sizes in $PROFILE"; return; fi
  all=$(nodes_for_run)
  [ -n "$all" ] || die "no cluster to measure; run make cluster-init and make cluster-join first"
  primary=$(primary_among "$all")
  nodes=$all
  printf '%-16s %10s %10s %10s %10s\n' NODE ALLOC_CPU ALLOC_MEM FREE_CPU FREE_MEM
  printf '%s\n' "$nodes" | awk '{ printf "%-16s %9.1f %8.1fGi %9.1f %8.1fGi\n", $1, $2/1000, $3/1024, $4/1000, $5/1024 }'
  say
  printf '%-16s %-9s %6s %8s %9s %9s  %s\n' STAGE SIZE CPUS MEMORY FITS_NOW AT_ONCE NOTE
  for s in $(stages); do
    sizes=$(stage_sizes "$s")
    # A stage this profile only adds to (a node_label), its command and sizes in the manifest.
    sized "$sizes" || { printf '%-16s %s\n' "$s" "no size in this profile: it is declared in the project's manifest (primary-facilitator capacity, in the project)"; continue; }
    nodes=$(stage_nodes "$s" "$all" "$primary")  # a stage kept off the primary does not count its room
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
  # The part of the cluster a stage leaves idle whatever is free: say it, with what would change it.
  for s in $(stages); do
    sized "$(stage_sizes "$s")" || continue
    read -r label cpus mem <<<"$(stage_sizes "$s" | head -n 1)"
    stage_never_on "$s" "$all" "$primary" | while read -r node why; do
      case $why in
        primary) say "$s never runs on $node: it starts containers, and the primary takes such a stage only with primary_privileged_jobs = 1" ;;
        label) say "$s never runs on $node: it lacks the label the stage is kept to ($(pget "stage.$s.node_label"))" ;;
        *) say "$s never runs on $node: its smallest size ($label, $cpus CPU / $mem) is more than the node offers ($(printf '%s\n' "$all" | awk -v n="$node" '$1 == n { printf "%g CPU / %.1fGi", $2 / 1000, $3 / 1024 }'))" ;;
      esac
    done
  done
}

# The same facts as project-capacity, tab-separated, for the command-line interface:
#   node  <name> <alloc_millicpu> <alloc_Mi> <free_millicpu> <free_Mi>
#   primary <name>                              the node that is the primary, when it takes test jobs
#   size  <stage> <label> <millicpu> <Mi> <fits_now> <fits_ever> <runs_at_once> <chosen 0|1>
#   never <stage> <node> <primary|label|size>        a node no run of the stage can ever go to (stage_never_on)
cmd_project_capacity_raw() {
  local all nodes primary s sizes label cpus mem chosen first FITS_SLOTS
  need_project
  all=$(nodes_for_run)
  [ -z "$all" ] || printf '%s\n' "$all" | awk '{ printf "node\t%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $4, $5 }'
  primary=$(primary_among "$all")
  [ -z "$primary" ] || printf 'primary\t%s\n' "$primary"
  for s in $(stages); do
    sizes=$(stage_sizes "$s")
    sized "$sizes" || continue
    nodes=$(stage_nodes "$s" "$all" "$primary")
    # A stage with its own Docker daemon also needs a free docker-runs where a node carries them.
    FITS_SLOTS=0
    [ "$(pget "stage.$s.inner_docker")" != 1 ] || FITS_SLOTS=1
    [ -z "$all" ] || stage_never_on "$s" "$all" "$primary" | awk -v s="$s" '{ printf "never\t%s\t%s\t%s\n", s, $1, $2 }'
    first=$(printf '%s\n' "$sizes" | head -n 1 | cut -d' ' -f1)
    chosen=$(printf '%s\n' "$sizes" | while read -r label cpus mem; do
      [ "$(printf '%s\n' "$nodes" | fits 4 5 "$cpus" "$mem")" -gt 0 ] && echo "$label" || true
    done | tail -n 1)
    printf '%s\n' "$sizes" | while read -r label cpus mem; do
      printf 'size\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$s" "$label" "$(to_millicpu "$cpus")" "$(to_mi "$mem")" \
        "$(printf '%s\n' "$nodes" | fits 4 5 "$cpus" "$mem")" "$(printf '%s\n' "$nodes" | fits 2 3 "$cpus" "$mem")" \
        "$(printf '%s\n' "$nodes" | awk -v c="$(to_millicpu "$cpus")" -v m="$(to_mi "$mem")" -v sl="$FITS_SLOTS" '{ a = int($4 / c); b = int($5 / m); r = (a < b ? a : b); if (sl == 1 && NF >= 7 && $7 < r) r = $7; if (r > 0) n += r } END { print n + 0 }')" \
        "$([ "$label" = "${chosen:-$first}" ] && echo 1 || echo 0)"
    done
  done
}

# ---------------------------------------------------------------- project-sync

cmd_project_sync() {
  local ns id src args=() qc qm
  need_project
  ns=primary-facilitator-$PROJECT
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
  # pipeline_source = primary: jobs fetch commits (pushed or not) from the project's sources on
  # this machine, through a read-only git service that only pods of the cluster can reach. One
  # repository whoever asks: a run here puts its commit there, a client's commit arrives there, so
  # the service is never pointed elsewhere while a job of the other side is fetching.
  source_manifest() {
    local image
    image=$(cat "$STATE/images/$PROJECT" 2>/dev/null || true)
    [ -n "$image" ] || die "pipeline_source = primary needs the runner image first: make image-build image-push"
    cat <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: source
  namespace: $ns
  labels: {$LABEL/part: source, $LABEL/project: "$PROJECT"}
spec:
  replicas: 1
  selector:
    matchLabels: {$LABEL/part: source}
  template:
    metadata:
      labels: {$LABEL/part: source, $LABEL/project: "$PROJECT"}
    spec:
      nodeSelector: {$LABEL/role: primary}
      tolerations:
        - {key: CriticalAddonsOnly, operator: Exists}
      securityContext: {runAsUser: $(id -u), runAsGroup: $(id -g)}
      containers:
        - name: git
          # The project's own runner image, which carries git; this node reads it from the
          # registry it hosts.
          image: localhost:$(registry_port)/$image
          command: ["git", "-c", "uploadpack.allowAnySHA1InWant=true", "daemon", "--reuseaddr",
                    "--export-all", "--base-path=/src", "--informative-errors", "/src"]
          ports:
            - {containerPort: 9418}
          # The service sends a job here only once the daemon accepts connections.
          readinessProbe:
            tcpSocket: {port: 9418}
            periodSeconds: 2
          resources:
            requests: {cpu: 50m, memory: 64Mi}
          volumeMounts:
            # Only the repository's .git directory: commits and refs of every worktree, and
            # none of the working tree, where gitignored credentials live.
            - {name: repository, mountPath: /src/$PROJECT, readOnly: true}
      volumes:
        - name: repository
          hostPath: {path: "$STATE/sources/$PROJECT/.git", type: Directory}
---
apiVersion: v1
kind: Service
metadata:
  name: source
  namespace: $ns
  labels: {$LABEL/part: source, $LABEL/project: "$PROJECT"}
spec:
  selector: {$LABEL/part: source}
  ports:
    - {port: 9418, targetPort: 9418}
---
# Only pods of this project's namespace may read its source.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: source
  namespace: $ns
  labels: {$LABEL/part: source, $LABEL/project: "$PROJECT"}
spec:
  podSelector:
    matchLabels: {$LABEL/part: source}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {}
      ports:
        - {port: 9418}
YAML
  }
  for id in $(secret_ids); do
    src=$(pget "secret_file.$id.source")
    secret_source_ok "$src" || die "secret_file.$id.source must name a file under $SECRETS/$PROJECT/, not '$src'"
    src=$SECRETS/$PROJECT/$src
    [ -f "$src" ] || die "secret file missing: $src (make project-check)"
    args+=("--from-file=$id=$src")
  done
  if dry; then
    plan @local "kubectl apply   (namespace $ns, quota cpu ${qc:-unbounded}, memory ${qm:-unbounded})"
    [ "${#args[@]}" = 0 ] || plan @local "secret $ns/files <- $(secret_ids | tr '\n' ' ')(file contents read by kubectl, never printed)"
    [ ! -f "$SECRETS/$PROJECT/env" ] || plan @local "secret $ns/env <- $SECRETS/$PROJECT/env"
    [ "$(pget pipeline_source)" != primary ] || plan @local "kubectl apply   (read-only git service $ns/source over $STATE/sources/$PROJECT, reachable from pods only)"
    return
  fi
  manifest | kc apply -f -
  if [ "$(pget pipeline_source)" = primary ]; then
    [ -d "$STATE/sources/$PROJECT/.git" ] || git init -q "$STATE/sources/$PROJECT"
    source_manifest | kc apply -f -
    kc -n "$ns" rollout status deployment/source --timeout=180s
  else
    kc -n "$ns" delete deployment,service source --ignore-not-found >/dev/null
  fi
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
  benchmark) need_project; if dry; then plan @local "read-only: print $STATE/benchmarks/$PROJECT (runs.tsv, summary.txt)"; else benchmark_summary; fi ;;
  capacity) cmd_project_capacity ;;
  capacity-raw) cmd_project_capacity_raw ;;
  sync) cmd_project_sync ;;
  *) die "usage: $0 add|list|check|capacity|sync" ;;
esac
