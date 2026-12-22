#!/usr/bin/env bash
# Pipelines: a project's test stack divided among the nodes of the cluster, service by service.
# Normally run through `make` (see `make help`). Design: docs/findings/pipelines-across-nodes.md.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/project.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/project.sh"

PIPELINES=$LOCAL/pipelines
MODULE=$ROOT/terraform/pipeline
NAME=${NAME:-}
NODES=${NODES:-}
ACCEPT=${ACCEPT:-0}

need_name() {
  [ -n "$NAME" ] || die "name the pipeline: NAME=pipeline-1"
  [[ $NAME =~ ^[a-z][a-z0-9-]*$ ]] || die "a pipeline's name is lower-case letters, digits and dashes: $NAME"
}

# services — one line per service the profile declares: name millicpu Mi shares-a-node-with.
services() {
  local s
  for s in $(awk -F'[.= ]' '/^service\.[a-z0-9-]+\./ { if (!seen[$2]++) print $2 }' "$PROFILE"); do
    case $(pget "service.$s.prefers") in '' | cpu | disk) ;; *) die "service.$s.prefers must be cpu or disk" ;; esac
    [ -n "$(pget "service.$s.cpus")" ] && [ -n "$(pget "service.$s.memory")" ] ||
      die "service $s needs both service.$s.cpus and service.$s.memory in $PROFILE"
    printf '%s %s %s %s\n' "$s" "$(to_millicpu "$(pget "service.$s.cpus")")" "$(to_mi "$(pget "service.$s.memory")")" "$(pget "service.$s.with")"
  done
}

# held_nodes — the nodes that belong to another pipeline: a node carries one pipeline.
held_nodes() {
  local f
  for f in "$PIPELINES"/*.conf; do
    [ -f "$f" ] && [ "$(basename "$f" .conf)" != "$NAME" ] || continue
    awk '$1 == "node" { print $2 }' "$f"
  done
}

# offered_nodes — name millicpu Mi of each test node this pipeline may use.
offered_nodes() {
  local held usable=''
  held=$(held_nodes)
  # Only machines that can take work now: a node that is off or held back cannot carry a service.
  if [ -z "${PRIMARY_FACILITATOR_NODES_FILE:-}" ]; then
    usable=$(kc get nodes -l "$LABEL/role=test" -o jsonpath='{range .items[*]}{.metadata.name} {.spec.unschedulable} {range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"\n"}{end}' |
      awk '$NF == "True" && NF == 2 { print $1 }')
    kc get nodes -l "$LABEL/role=test" --no-headers 2>/dev/null | awk '$2 != "Ready" { printf "not offered: %s is %s\n", $1, $2 }' >&2
  fi
  node_capacity | while read -r name cpu mem _rest; do
    printf '%s\n' "$held" | grep -x "$name" >/dev/null && continue
    [ -n "${PRIMARY_FACILITATOR_NODES_FILE:-}" ] || printf '%s\n' "$usable" | grep -x "$name" >/dev/null || continue
    [ -z "$NODES" ] || printf '%s\n' $NODES | grep -x "$name" >/dev/null || continue
    printf '%s %s %s\n' "$name" "$cpu" "$mem"
  done
}

cmd_pipeline_plan() {
  local conf nodes work answer flags=()
  need_name
  need_project
  conf=$PIPELINES/$NAME.conf
  if dry; then plan @local "read-only until accepted: divide the services of $PROFILE among the test nodes, then write $conf"; return; fi
  [ ! -f "$conf" ] || [ "$(conf_get project "$conf")" = "$PROJECT" ] || die "$NAME already belongs to project $(conf_get project "$conf")"
  nodes=$(offered_nodes)
  [ -n "$nodes" ] || die "no test node is free for $NAME: none joined, the cluster does not answer, or every node belongs to another pipeline (make pipeline-list)"
  work=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" EXIT
  printf '%s\n' "$nodes" >"$work/nodes"
  services >"$work/services"
  : >"$work/taken"
  # What make node-benchmark measured, and what each service says it is hungry for.
  local f s
  for f in "$STATE"/nodes/*.benchmark; do
    [ -f "$f" ] || continue
    printf '%s %s %s\n' "$(basename "$f" .benchmark)" "$(sed -n 's/^cpu_single=//p' "$f")" "$(sed -n 's/^disk_sync_write_iops=//p' "$f")"
  done >"$work/scores"
  for s in $(awk '{ print $1 }' "$work/services"); do
    [ -z "$(pget "service.$s.prefers")" ] || printf '%s %s\n' "$s" "$(pget "service.$s.prefers")"
  done >"$work/prefers"
  flags+=(--scores "$work/scores" --prefers "$work/prefers")
  [ "$ACCEPT" != 1 ] || flags+=(--accept)
  if [ -f "$conf" ]; then
    awk '$1 == "place" { print $2, $3 }' "$conf" >"$work/keep"
    flags+=(--keep "$work/keep")
  fi
  say "$NAME for $PROJECT: $(grep -c . "$work/services") service(s) among $(grep -c . "$work/nodes") node(s)" >&2
  answer=$("$ROOT/scripts/pipeline-plan.py" --nodes "$work/nodes" --services "$work/services" --taken "$work/taken" "${flags[@]}") || exit 1
  mkdir -p "$PIPELINES"
  {
    say "# Pipeline $NAME: the division accepted in make pipeline-plan. Re-run that command to change it."
    say "project = $PROJECT"
    say "quota_millicpu = $(awk '{ n += $2 } END { print n + 0 }' "$work/nodes")"
    say "quota_mi = $(awk '{ n += $3 } END { print n + 0 }' "$work/nodes")"
    printf '%s\n' "$answer" | awk '$1 == "runners" { printf "runners_millicpu = %s\nrunners_mi = %s\n", $2, $3 }'
    awk '{ print "node", $1 }' "$work/nodes"
    printf '%s\n' "$answer" | grep '^place '
  } >"$conf"
  say "saved $conf. Next: make pipeline-apply NAME=$NAME"
}

need_pipeline() {
  need_name
  PIPELINE_CONF=$PIPELINES/$NAME.conf
  [ -f "$PIPELINE_CONF" ] || die "no pipeline $NAME; start with: make pipeline-plan NAME=$NAME"
  PROJECT=$(conf_get project "$PIPELINE_CONF")
}

# tfvars — the accepted division as Terraform variables (JSON).
tfvars() {
  awk -v project="$PROJECT" -v name="$NAME" -v kube="$KUBECONFIG_FILE" '
    $1 == "quota_millicpu" { qc = $3 } $1 == "quota_mi" { qm = $3 }
    $1 == "node" { nodes = nodes (nodes ? ", " : "") "\"" $2 "\"" }
    $1 == "place" { place = place (place ? ", " : "") "\"" $2 "\": \"" $3 "\"" }
    END { printf "{\n  \"kubeconfig\": \"%s\",\n  \"project\": \"%s\",\n  \"name\": \"%s\",\n  \"nodes\": [%s],\n  \"placement\": {%s},\n  \"quota_millicpu\": %d,\n  \"quota_mi\": %d\n}\n", kube, project, name, nodes, place, qc, qm }' "$PIPELINE_CONF"
}

tf() { TF_DATA_DIR=$STATE/terraform TF_IN_AUTOMATION=1 terraform -chdir="$MODULE" "$@"; }

cmd_pipeline_apply() {
  need_pipeline
  local vars=$PIPELINES/$NAME.tfvars.json state=$PIPELINES/$NAME.tfstate
  if dry; then
    plan @local "write $vars"
    plan @local "terraform -chdir=$MODULE apply -state=$state -var-file=$vars   (namespace primary-facilitator-$PROJECT-$NAME, quota, placement, a mark on $(grep -c '^node ' "$PIPELINE_CONF") node(s))"
    return
  fi
  have terraform || die "terraform is not installed on this machine; it manages the standing part of a pipeline"
  [ -f "$KUBECONFIG_FILE" ] || die "no cluster yet; run make cluster-init first"
  tfvars >"$vars"
  tf init -input=false -lockfile=readonly >/dev/null || tf init -input=false >/dev/null
  tf apply -input=false -auto-approve -state="$state" -var-file="$vars"
  say "$NAME is in place: namespace primary-facilitator-$PROJECT-$NAME"
}

cmd_pipeline_list() {
  local f name
  if dry; then plan @local "read-only: the pipelines under $PIPELINES"; return; fi
  printf '%-14s %-18s %6s %9s %-9s %-10s %s\n' PIPELINE PROJECT NODES SERVICES APPLIED STATE DIVISION
  for f in "$PIPELINES"/*.conf; do
    [ -f "$f" ] || continue
    name=$(basename "$f" .conf)
    printf '%-14s %-18s %6s %9s %-9s %-10s %s\n' "$name" "$(conf_get project "$f")" "$(grep -c '^node ' "$f")" "$(grep -c '^place ' "$f")" \
      "$([ -s "$PIPELINES/$name.tfstate" ] && echo yes || echo no)" "$(NAME=$name claim_state)" \
      "$(awk '$1 == "place" { on[$3] = on[$3] " " $2 } END { for (n in on) printf "%s:%s  ", n, on[n] }' "$f")"
  done
}

# need_stack — sets PROFILE, STACK (the project's stack directory) and OVERLAY for this pipeline.
need_stack() {
  PROFILE=$PROJECTS/$PROJECT.conf
  [ -z "${PRIMARY_FACILITATOR_PROFILE:-}" ] || PROFILE=$PRIMARY_FACILITATOR_PROFILE
  [ -f "$PROFILE" ] || die "no profile for project $PROJECT"
  STACK=$(pget pipeline_stack)
  [ -n "$STACK" ] || die "the profile names no pipeline_stack (the directory of the project's test stack as cluster manifests)"
  STACK_IN=$STACK
  STACK=$(expand_home "$(pget checkout)")/$STACK
  OVERLAY=$PIPELINES/$NAME/overlay
}

# write_overlay STACK_DIR [TAG RUN] — the division as a kustomize overlay over a stack directory:
# each service's workload pinned to its node and given the requests the plan counted with. With
# TAG, every image the profile names (pipeline_image.<key> = <name used in the manifests>) is
# taken from the cluster registry at that tag, and everything is labelled with the run.
write_overlay() {
  local stack=$1 tag=${2:-} run=${3:-} base s node key
  mkdir -p "$OVERLAY"
  base=$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$stack" "$OVERLAY")
  {
    say "# Generated by make pipeline-render / pipeline-run from $PIPELINE_CONF. Do not edit."
    say "apiVersion: kustomize.config.k8s.io/v1beta1"
    say "kind: Kustomization"
    say "namespace: primary-facilitator-$PROJECT-$NAME"
    say "resources:"
    say "  - $base"
    if [ -n "$tag" ]; then
      say "labels:"
      say "  - pairs: {$LABEL/run: \"$run\"}"
      say "    includeTemplates: true"
      if grep -q '^pipeline_image\.' "$PROFILE"; then
        say "images:"
        for key in $(awk -F'[.= ]' '/^pipeline_image\.[a-z0-9-]+/ { print $2 }' "$PROFILE"); do
          say "  - {name: \"$(pget "pipeline_image.$key")\", newName: $REGISTRY_NAME/primary-facilitator/$PROJECT/$key, newTag: \"$tag\"}"
        done
      fi
    fi
    say "patches:"
    awk '$1 == "place" { print $2, $3 }' "$PIPELINE_CONF" | while read -r s node; do
      say "  - target: {kind: \"(Deployment|StatefulSet)\", name: $s}"
      say "    patch: |-"
      say "      - {op: add, path: /spec/template/spec/nodeSelector, value: {kubernetes.io/hostname: $node}}"
      say "      - {op: add, path: /spec/template/spec/tolerations, value: [{key: $LABEL/pipeline, operator: Equal, value: $NAME, effect: NoSchedule}]}"
      say "      - {op: add, path: /spec/template/spec/containers/0/resources, value: {requests: {cpu: $(to_millicpu "$(pget "service.$s.cpus")")m, memory: $(to_mi "$(pget "service.$s.memory")")Mi}, limits: {memory: $(to_mi "$(pget "service.$s.memory")")Mi}}}"
    done
  } >"$OVERLAY/kustomization.yaml"
}

cmd_pipeline_render() {
  need_pipeline
  need_stack
  if dry; then plan @local "write $OVERLAY/kustomization.yaml over $STACK"; return; fi
  [ -f "$STACK/kustomization.yaml" ] || die "$STACK has no kustomization.yaml"
  # With REF=, the overlay a run of that commit would apply: its images and its label as well.
  if [ -n "${REF:-}" ]; then
    local sha
    sha=$(git -C "$(expand_home "$(pget checkout)")" rev-parse -q --verify "$REF^{commit}" 2>/dev/null) || die "REF=$REF is not a commit"
    write_overlay "$STACK" "$(printf '%s' "$sha" | cut -c1-12)" "$NAME-$(printf '%s' "$sha" | cut -c1-12)"
  else write_overlay "$STACK"; fi
  say "$OVERLAY"
}

# ---------------------------------------------------------------- the claim on a pipeline
#
# A pipeline tests one commit at a time. Whoever uses it holds a claim: a directory beside the
# division, made in one step so that two requests in the same moment cannot both get it. It says
# who asked, for which commit, since when and at which step the run is. The claim stays while a
# stack is kept (KEEP=1) and is given back by the run itself, by pipeline-cancel or by
# pipeline-release.

# kv_set KEY VALUE FILE — set "KEY = VALUE" in a state file that other processes read while it
# changes: the new content replaces the file in one step, so nobody reads half of it.
kv_set() {
  awk -v k="$1" -v v="$2" '$1 == k && $2 == "=" { print k " = " v; done = 1; next } { print } END { if (!done) print k " = " v }' "$3" >"$3.new.$$" && mv -f "$3.new.$$" "$3"
}

claim_dir() { printf '%s' "$PIPELINES/$NAME.claim"; }
claim_get() { conf_get "$1" "$(claim_dir)/info"; }
claim_set() { [ ! -f "$(claim_dir)/info" ] || kv_set "$1" "$2" "$(claim_dir)/info"; }
# claim_alive — a run holds the pipeline and its process is there.
claim_alive() {
  local pid
  pid=$(claim_get pid)
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}
# claim_state — free | running | kept | abandoned (held by a run that is gone).
claim_state() {
  local since
  [ -d "$(claim_dir)" ] || { printf free; return; }
  since=$(claim_get since)
  if [ "$(claim_get step)" = kept ]; then printf kept
  elif claim_alive; then printf running
  # Just taken: the run's process is being started, and the process recorded first may be the
  # one that starts it. A claim this young is never judged by its process: on a loaded primary a
  # second request read "no process", then the process as it was written, and took the pipeline
  # from a run that was starting.
  elif [ -z "$since" ] || [ $(($(date +%s) - since)) -lt 30 ]; then printf running
  else printf abandoned; fi
}
claim_who() { printf 'commit %s, asked for by %s %s ago, at step: %s' "$(claim_get tag)" "$(claim_get client)" "$(ago "$(claim_get since)")" "$(claim_get step)"; }
ago() {
  local s=$(($(date +%s) - ${1:-0}))
  if [ "$s" -ge 3600 ]; then printf '%dh%02dm' $((s / 3600)) $((s % 3600 / 60)); elif [ "$s" -ge 60 ]; then printf '%dm%02ds' $((s / 60)) $((s % 60)); else printf '%ds' "$s"; fi
}

# claim_take SHA TAG RECORD — or die saying who holds the pipeline. One request at a time judges
# and takes the claim: two that both found it abandoned each removed it and made their own, and
# one removed the claim the other had just made (met: the losing request ended with "mv: cannot
# stat …/info.new" instead of naming who holds the pipeline). The lock is let go before the run
# is started, so the run does not hold it; a request that dies lets it go by exiting.
claim_take() {
  local dir
  dir=$(claim_dir)
  mkdir -p "$PIPELINES"
  if have flock; then exec 8>"$PIPELINES/$NAME.claim-lock"; flock 8; fi
  case $(claim_state) in
    running) die "$NAME is taken: $(claim_who). One commit at a time: make pipeline-status, pipeline-cancel NAME=$NAME" ;;
    kept) die "$NAME holds a stack that was kept (KEEP=1): $(claim_who). Give it back first: make pipeline-release NAME=$NAME" ;;
    abandoned)
      warn "$NAME was left taken by a run that is gone ($(claim_who)); taking it over"
      rm -rf "$dir" ;;
  esac
  mkdir "$dir" 2>/dev/null || die "$NAME was taken this moment by another request: make pipeline-status"
  printf 'commit = %s\ntag = %s\nclient = %s\nsince = %s\nstep = starting\nrecord = %s\npid =\n' \
    "$1" "$2" "${PRIMARY_FACILITATOR_CLIENT:-primary}" "$(date +%s)" "$3" >"$dir/info.new" && mv -f "$dir/info.new" "$dir/info"
  exec 8>&-
}

# pipeline_nodes — the nodes of this pipeline's division.
pipeline_nodes() { awk '$1 == "node" { print $2 }' "$PIPELINES/$NAME.conf"; }

# close_nodes / open_nodes — while a run holds the pipeline its nodes take nothing but that run:
# a taint only the run's stack and test jobs are let past. Work already running there is left
# to finish. The taint carries this tool's own key and nothing else on the node is touched.
close_nodes() {
  local n
  for n in $(pipeline_nodes); do kc taint nodes "$n" "$LABEL/pipeline=$NAME:NoSchedule" --overwrite >/dev/null || return 1; done
}
open_nodes() {
  local n
  for n in $(pipeline_nodes); do kc taint nodes "$n" "$LABEL/pipeline:NoSchedule-" >/dev/null 2>&1 || true; done
}

# nodes_ready — every node of the division is up, takes work and carries the pipeline's mark;
# else says which is not and why.
nodes_ready() {
  local seen n line bad=0
  resume_returned
  seen=$(kc get nodes -l "$LABEL/pipeline.$NAME=$PROJECT" -o jsonpath='{range .items[*]}{.metadata.name} {.spec.unschedulable} {range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"\n"}{end}' 2>/dev/null || true)
  for n in $(pipeline_nodes); do
    line=$(printf '%s\n' "$seen" | awk -v n="$n" '$1 == n')
    if [ -z "$line" ]; then warn "node $n does not carry the mark of $NAME, or has left the cluster: make pipeline-apply NAME=$NAME (make cluster-status)"; bad=1
    elif [ "$(printf '%s' "$line" | awk '{ print NF, $NF }')" != "2 True" ]; then warn "node $n is not ready or is held back from work: make cluster-status (make node-resume NODE=$n)"; bad=1; fi
  done
  return "$bad"
}

# Secrets of the stack. A service receives a credential from one of two Secrets a run creates in
# the pipeline's namespace before the stack, and removes with it:
#   primary-facilitator-env    the variables of config/local/secrets/<project>/pipeline.env
#   primary-facilitator-files  one key per pipeline_secret_file.<id>.source, a file in that directory
# The project's manifests name them (envFrom, a secret volume). They are apart from the secrets
# of the jobs on purpose: a service gets what is named for the stack and nothing else.
STACK_ENV=primary-facilitator-env
STACK_FILES=primary-facilitator-files
stack_secret_ids() { awk -F'[.= ]' '/^pipeline_secret_file\.[A-Za-z0-9_-]+\.source/ { if (!seen[$2]++) print $2 }' "$PROFILE"; }
stack_secret_source() { printf '%s' "$SECRETS/$PROJECT/$(pget "pipeline_secret_file.$1.source")"; }

# stack_secrets_check — every file the profile names for the stack exists; says which does not.
stack_secrets_check() {
  local id src bad=0
  for id in $(stack_secret_ids); do
    src=$(pget "pipeline_secret_file.$id.source")
    case $src in '' | /* | *..*) warn "pipeline_secret_file.$id.source must name a file under $SECRETS/$PROJECT/, not '$src'"; bad=1; continue ;; esac
    [ -f "$SECRETS/$PROJECT/$src" ] || { warn "secret file of the stack missing: $SECRETS/$PROJECT/$src (pipeline_secret_file.$id.source)"; bad=1; }
  done
  return "$bad"
}

# stack_secrets_names — what a run would give the stack, by name only.
stack_secrets_names() {
  local out=''
  [ ! -f "$SECRETS/$PROJECT/pipeline.env" ] || out="$STACK_ENV (pipeline.env)"
  [ -z "$(stack_secret_ids)" ] || out="${out:+$out, }$STACK_FILES ($(stack_secret_ids | tr '\n' ' ' | sed 's/ $//'))"
  printf '%s' "$out"
}

# stack_secrets NAMESPACE RUN — create them, labelled with the run so that they go with its stack.
# The contents are read by kubectl from the files and are never printed.
stack_secrets() {
  local ns=$1 run=$2 id args=()
  labelled() { awk -v l="$LABEL/run" -v r="$run" '{ print } /^metadata:/ { print "  labels:"; print "    " l ": \"" r "\"" }'; }
  if [ -f "$SECRETS/$PROJECT/pipeline.env" ]; then
    kc -n "$ns" create secret generic "$STACK_ENV" --from-env-file="$SECRETS/$PROJECT/pipeline.env" --dry-run=client -o yaml | labelled | kc apply -f - >/dev/null || return 1
  fi
  for id in $(stack_secret_ids); do args+=("--from-file=$id=$(stack_secret_source "$id")"); done
  if [ "${#args[@]}" -gt 0 ]; then
    kc -n "$ns" create secret generic "$STACK_FILES" "${args[@]}" --dry-run=client -o yaml | labelled | kc apply -f - >/dev/null || return 1
  fi
}

# clear_stack NAMESPACE — remove what any run put into the pipeline's namespace. The standing
# part (quota, the recorded division) carries no run label and stays.
clear_stack() {
  kc -n "$1" delete all,configmaps,secrets,persistentvolumeclaims,ingresses,networkpolicies -l "$LABEL/run" \
    --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1 || return 1
  kc -n "$1" delete pvc --all --ignore-not-found >/dev/null 2>&1 || true
}

# latest_record — the newest run of this pipeline (its files' common path without extension).
latest_record() {
  local f
  f=$(ls -1 "$PIPELINES/$NAME/runs"/*.log 2>/dev/null | tail -n 1)
  [ -z "$f" ] || printf '%s' "${f%.log}"
}

# follow_record RECORD PID — print the run's log as it grows, until the run ends; then exit with
# the run's own code. Leaving it (Ctrl-C) leaves the run alone: it belongs to the primary.
follow_record() {
  local record=$1 pid=$2 code
  trap 'printf "\n"; say "no longer following; the run continues on the primary: make pipeline-status | pipeline-wait | pipeline-cancel NAME=$NAME"; exit 130' INT TERM
  if [ -n "$pid" ]; then tail -n +1 -f --pid="$pid" "$record.log" 2>/dev/null || true; else cat "$record.log"; fi
  code=$(conf_get exit "$record.result")
  [ -n "$code" ] || { warn "the run ended without recording a verdict (was the primary restarted?): make pipeline-release NAME=$NAME"; exit 93; }
  exit "$code"
}

# One commit through the pipeline: its images, its stack on the nodes of the division, the
# project's test stages against that stack, one verdict, the stack removed. The run belongs to
# the primary: it is started detached and goes on when the terminal that asked for it is gone.
cmd_pipeline_run() {
  need_pipeline
  need_stack
  local ns=primary-facilitator-$PROJECT-$NAME dir ref sha tag build stages timeout limit record pid
  dir=$(expand_home "$(pget checkout)")
  ref=${REF:-HEAD}
  sha=$(git -C "$dir" rev-parse -q --verify "$ref^{commit}" 2>/dev/null) || die "REF=$ref is not a commit in $dir"
  tag=$(printf '%s' "$sha" | cut -c1-12)
  build=$(pget pipeline_build)
  stages=$(pget pipeline_stages)
  timeout=$(pget pipeline_ready_minutes)
  limit=$(pget pipeline_run_minutes)
  [[ ${limit:-120} =~ ^[1-9][0-9]*$ ]] || die "pipeline_run_minutes must be a number of minutes: $limit"
  [ -n "$stages" ] || die "the profile names no pipeline_stages (the stages that test against the stack)"
  if dry; then
    plan @local "take $NAME for commit $tag (one commit at a time; the whole run may take ${limit:-120} min)"
    plan @local "check that every node of $NAME is ready and carries its mark: $(pipeline_nodes | tr '\n' ' ')"
    plan @local "kubectl taint nodes … $LABEL/pipeline=$NAME:NoSchedule   (the nodes take nothing but this run until it ends)"
    plan @local "kubectl delete, in $ns, whatever an earlier run left"
    [ -z "$build" ] || plan @local "in a clean checkout of $tag: $build   (PRIMARY_FACILITATOR_IMAGE_REPOSITORY=localhost:$(registry_port)/primary-facilitator/$PROJECT PRIMARY_FACILITATOR_IMAGE_TAG=$tag)"
    stack_secrets_check || die "a secret file of the stack is missing"
    [ -z "$(stack_secrets_names)" ] || plan @local "secrets in $ns, removed with the stack: $(stack_secrets_names)   (contents read by kubectl, never printed)"
    plan @local "kubectl apply -k $OVERLAY   (the stack of $tag in $ns, each service on its node)"
    plan @local "wait up to ${timeout:-10} min for: $(awk '$1 == "place" { printf "%s ", $2 }' "$PIPELINE_CONF")"
    plan @local "run the stages '$stages' of $tag against the stack, priority land"
    PRIMARY_FACILITATOR_PIPELINE=$NAME PRIMARY_FACILITATOR_PIPELINE_NAMESPACE=$ns DRY_RUN=1 STAGES=$stages STAGE='' REF=$sha PRIORITY=land PROJECT=$PROJECT \
      "$ROOT/scripts/test.sh" run | grep -E 'dry-run|PRIMARY_FACILITATOR_(PIPELINE|SHARD)'
    plan @local "kubectl delete -k $OVERLAY; delete the volume claims left in $ns   (KEEP=1 leaves the stack up and the pipeline taken)"
    return
  fi
  [ -s "$PIPELINES/$NAME.tfstate" ] || die "$NAME is planned but not applied: make pipeline-apply NAME=$NAME"
  stack_secrets_check || die "a secret file of the stack is missing; nothing was started"
  have setsid || die "setsid is not installed on this machine (package util-linux); a run is started detached with it"
  mkdir -p "$PIPELINES/$NAME/runs"
  record=$PIPELINES/$NAME/runs/$(date +%Y%m%d-%H%M%S)-$tag
  claim_take "$sha" "$tag" "$record"
  : >"$record.log"
  NAME=$NAME REF=$sha KEEP=${KEEP:-0} PROJECT=$PROJECT PIPELINE_RECORD=$record setsid "$0" work </dev/null >>"$record.log" 2>&1 &
  pid=$!
  claim_set pid "$pid"
  if [ "${WAIT:-1}" != 1 ]; then
    say "$NAME is testing commit $tag on the primary. make pipeline-status | pipeline-wait | pipeline-logs | pipeline-cancel NAME=$NAME"
    return
  fi
  follow_record "$record" "$pid"
}

# The run itself. Started by pipeline-run in a session of its own; its output is the run's log.
cmd_pipeline_work() {
  need_pipeline
  need_stack
  local ns=primary-facilitator-$PROJECT-$NAME dir sha tag run tree build stages rc=0 s kind timeout limit record=${PIPELINE_RECORD:-} claim started watchdog
  [ -n "$record" ] && [ -d "$(claim_dir)" ] && [ "$(claim_get record)" = "$record" ] || die "work is started by pipeline-run, which takes the pipeline first"
  claim=$(claim_dir)
  claim_set pid "$$"
  dir=$(expand_home "$(pget checkout)")
  sha=$REF
  tag=$(printf '%s' "$sha" | cut -c1-12)
  run=$NAME-$tag
  build=$(pget pipeline_build)
  stages=$(pget pipeline_stages)
  timeout=$(pget pipeline_ready_minutes)
  limit=$(pget pipeline_run_minutes)
  started=$(date +%s)
  tree=$(mktemp -d)
  finish() {
    local code=$? verdict
    trap '' INT TERM
    # A signal can end the run inside a command whose output was being discarded; what follows
    # belongs in the run's log.
    exec 1>&3 2>&4
    kill "$watchdog" 2>/dev/null || true
    [ ! -f "$claim/timed-out" ] || { code=93; warn "[$run] stopped: the run took longer than ${limit:-120} min (pipeline_run_minutes)"; }
    [ ! -f "$claim/cancelled" ] || { code=130; warn "[$run] cancelled"; }
    case $code in 0) verdict=passed ;; 96) verdict=not-prepared ;; 93) verdict=no-verdict ;; 130) verdict=cancelled ;; *) verdict=failed ;; esac
    [ ! -f "$claim/timed-out" ] || verdict=timed-out
    fans_after_work
    # A run stopped from outside leaves its test jobs on the cluster: they go with it.
    case $verdict in cancelled | timed-out)
      kc -n "primary-facilitator-$PROJECT" delete jobs -l "$LABEL/pipeline-run=$run" --ignore-not-found --wait=false >/dev/null 2>&1 || true ;;
    esac
    git -C "$dir" worktree remove --force "$tree/src" >/dev/null 2>&1 || true
    rm -rf "$tree"
    if [ "${KEEP:-0}" = 1 ] && [ "$verdict" != cancelled ] && [ "$verdict" != timed-out ]; then
      say "[$run] KEEP=1: the stack stays in $ns, $NAME stays taken and its nodes stay closed to other work; give it back with: make pipeline-release NAME=$NAME"
      claim_set step kept
      claim_set pid ''
    else
      claim_set step removing
      say "[$run] removing the stack"
      clear_stack "$ns" || warn "[$run] the stack was not removed cleanly; see: kubectl -n $ns get all"
      open_nodes
      rm -rf "$claim"
    fi
    printf 'pipeline = %s\nproject = %s\ncommit = %s\nclient = %s\nstarted = %s\nended = %s\nexit = %s\nverdict = %s\n' \
      "$NAME" "$PROJECT" "$sha" "${PRIMARY_FACILITATOR_CLIENT:-primary}" "$started" "$(date +%s)" "$code" "$verdict" >"$record.result"
    say "[$run] $verdict (exit $code) after $(ago "$started")"
    exit "$code"
  }
  exec 3>&1 4>&2
  trap finish EXIT
  trap 'exit 130' INT TERM
  # The whole run has a time limit: a build or a stage that hangs must not hold the pipeline
  # against everyone who waits for it.
  (sleep "$((${limit:-120} * 60))" && : >"$claim/timed-out" && kill -TERM -- "-$$") >/dev/null 2>&1 &
  watchdog=$!
  say "[$run] $NAME taken for commit $tag of $PROJECT, asked for by ${PRIMARY_FACILITATOR_CLIENT:-primary}; limit ${limit:-120} min"
  fans_for_work

  # The nodes of the division have to be there before anything is built for them, and from now
  # on they belong to this run.
  nodes_ready || { warn "[$run] not every node of $NAME can take the stack"; exit 96; }
  close_nodes || { warn "[$run] the nodes of $NAME could not be closed to other work"; exit 96; }
  say "[$run] the nodes of $NAME take nothing but this run: $(pipeline_nodes | tr '\n' ' ')"

  # A fresh stack for every commit: what a run that was killed, or a kept stack, left behind goes first.
  if [ -n "$(kc -n "$ns" get all,persistentvolumeclaims -l "$LABEL/run" -o name 2>/dev/null)" ]; then
    say "[$run] removing what an earlier run left in $ns"
    clear_stack "$ns" || { warn "[$run] what an earlier run left could not be removed"; exit 96; }
  fi

  # The stack and the build come from the commit, never from the working tree.
  git -C "$dir" worktree add --detach "$tree/src" "$sha" >/dev/null 2>&1 || { warn "could not check out $tag"; exit 96; }
  [ -f "$tree/src/$STACK_IN/kustomization.yaml" ] || { warn "commit $tag has no $STACK_IN/kustomization.yaml"; exit 96; }
  if [ -n "$build" ]; then
    claim_set step building
    say "[$run] building the images of $tag"
    (cd "$tree/src" && PRIMARY_FACILITATOR_COMMIT=$sha PRIMARY_FACILITATOR_IMAGE_TAG=$tag \
      PRIMARY_FACILITATOR_IMAGE_REPOSITORY=localhost:$(registry_port)/primary-facilitator/$PROJECT PRIMARY_FACILITATOR_PROJECT=$PROJECT \
      bash -c "$build") || { warn "[$run] the project's pipeline_build failed"; exit 96; }
  fi
  # The overlay needs the stack to stay where it points: keep a copy beside it for the run.
  rm -rf "$PIPELINES/$NAME/stack"
  mkdir -p "$PIPELINES/$NAME"
  cp -R "$tree/src/$STACK_IN" "$PIPELINES/$NAME/stack"
  write_overlay "$PIPELINES/$NAME/stack" "$tag" "$run"
  claim_set step stack
  if [ -n "$(stack_secrets_names)" ]; then
    if ! stack_secrets_check || ! stack_secrets "$ns" "$run"; then warn "[$run] the secrets of the stack could not be created"; exit 96; fi
    say "[$run] secrets for the stack: $(stack_secrets_names)"
  fi
  say "[$run] starting the stack in $ns"
  kc apply -k "$OVERLAY" >/dev/null || { warn "[$run] the stack could not be applied"; exit 96; }
  for s in $(awk '$1 == "place" { print $2 }' "$PIPELINE_CONF"); do
    kind=deployment
    kc -n "$ns" get statefulset "$s" >/dev/null 2>&1 && kind=statefulset
    if ! kc -n "$ns" rollout status "$kind/$s" --timeout="$((${timeout:-10} * 60))s" >/dev/null 2>&1; then
      warn "[$run] service $s did not become ready within ${timeout:-10} min:"
      kc -n "$ns" get pods -o wide 2>&1 | sed 's/^/    /' >&2
      exit 96
    fi
    say "[$run] $s ready on $(awk -v s="$s" '$1 == "place" && $2 == s { print $3 }' "$PIPELINE_CONF")"
  done
  claim_set step "testing: $stages"
  say "[$run] the stack is up; running: $stages"
  PRIMARY_FACILITATOR_PIPELINE=$NAME PRIMARY_FACILITATOR_PIPELINE_NAMESPACE=$ns PRIMARY_FACILITATOR_PIPELINE_RUN=$run STAGES=$stages STAGE='' REF=$sha PRIORITY=land PROJECT=$PROJECT \
    "$ROOT/scripts/test.sh" run || rc=$?
  exit "$rc"
}

# ---------------------------------------------------------------- the queue of a project
#
# A request names a project and a commit, not a pipeline. It waits its turn, first come first
# served, and takes the first pipeline of the project that is free. Like a run it belongs to
# the primary: the command that asked only follows it. Two requests for one commit become one run.

QUEUE=$PIPELINES/queue
rq_get() { conf_get "$1" "$2"; }

# project_pipelines — the applied pipelines of PROJECT, by name.
project_pipelines() {
  local f
  for f in "$PIPELINES"/*.conf; do
    [ -f "$f" ] && [ "$(conf_get project "$f")" = "$PROJECT" ] && [ -s "${f%.conf}.tfstate" ] || continue
    basename "$f" .conf
  done
}

# waiting_requests [PROJECT] — the request files still waiting, oldest first. A request whose
# process is gone (the primary was restarted) is dropped here, and so is the note of one served
# more than a day ago.
waiting_requests() {
  local f pid since now
  now=$(date +%s)
  for f in "$QUEUE"/${1:-*}/*.request; do
    [ -f "$f" ] || continue
    pid=$(rq_get pid "$f") since=$(rq_get since "$f")
    # Being written this moment: it counts as waiting.
    [ -n "$since" ] || { printf '%s\n' "$f"; continue; }
    if [ "$(rq_get state "$f")" = served ]; then
      [ $((now - ${since:-0})) -lt 86400 ] || rm -f "$f" "${f%.request}.log"
      continue
    fi
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -f "$f" "${f%.request}.log"; continue; fi
    if [ -z "$pid" ] && [ $((now - ${since:-0})) -ge 30 ]; then rm -f "$f" "${f%.request}.log"; continue; fi
    printf '%s\n' "$f"
  done
}

# running_for SHA — the pipeline of PROJECT that is testing that commit now, if any.
running_for() {
  local p
  for p in $(project_pipelines); do
    if [ "$(NAME=$p claim_state)" = running ] && [ "$(NAME=$p claim_get commit)" = "$1" ]; then printf '%s' "$p"; return; fi
  done
}

# follow_request FILE — wait with a request until a pipeline takes it, then follow the run.
follow_request() {
  local f=$1 id pos last='' pid
  id=$(basename "$f" .request)
  trap 'printf "\n"; say "no longer following; the request stays in the queue of the primary: make pipeline-status, or make pipeline-cancel REQUEST=$id"; exit 130' INT TERM
  while :; do
    [ -f "$f" ] || { warn "request $id was cancelled"; exit 130; }
    if [ "$(rq_get state "$f")" = served ]; then
      NAME=$(rq_get pipeline "$f")
      pid=$(rq_get pid "$f")
      kill -0 "$pid" 2>/dev/null || pid=''
      follow_record "$(rq_get record "$f")" "$pid"
    fi
    pos=$(waiting_requests "$PROJECT" | grep -n -x -F "$f" | cut -d: -f1)
    [ "${pos:-}" = "$last" ] || { say "request $id: waiting for a pipeline of $PROJECT, place ${pos:-?} in the queue"; last=${pos:-}; }
    sleep 1
  done
}

# Ask for a commit of a project to go through whichever of its pipelines is free first.
cmd_pipeline_request() {
  need_project
  local dir ref sha tag id f held same pid
  dir=$(expand_home "$(pget checkout)")
  ref=${REF:-HEAD}
  sha=$(git -C "$dir" rev-parse -q --verify "$ref^{commit}" 2>/dev/null) || die "REF=$ref is not a commit in $dir"
  tag=$(printf '%s' "$sha" | cut -c1-12)
  [ -n "$(pget pipeline_stages)" ] || die "the profile names no pipeline_stages (the stages that test against the stack)"
  if dry; then
    plan @local "join the run or the request of commit $tag of $PROJECT if there is one; else wait in the queue of $PROJECT for the first free pipeline of: $(project_pipelines | tr '\n' ' ')"
    plan @local "then as make pipeline-run on that pipeline"
    return
  fi
  [ -n "$(project_pipelines)" ] || die "$PROJECT has no applied pipeline: make pipeline-plan, then make pipeline-apply"
  have setsid || die "setsid is not installed on this machine (package util-linux); a request is started detached with it"
  # One run for one commit: join the run that is testing it, or the request that waits for it.
  held=$(running_for "$sha")
  if [ -n "$held" ]; then
    NAME=$held
    say "commit $tag of $PROJECT is being tested on $held ($(claim_who)); joining that run"
    [ "${WAIT:-1}" = 1 ] || return 0
    follow_record "$(claim_get record)" "$(claim_get pid)"
  fi
  same=$(for f in $(waiting_requests "$PROJECT"); do [ "$(rq_get commit "$f")" != "$sha" ] || { printf '%s' "$f"; break; }; done)
  if [ -n "$same" ]; then
    say "commit $tag of $PROJECT is already asked for by $(rq_get client "$same") (request $(basename "$same" .request)); joining that request"
    [ "${WAIT:-1}" = 1 ] || return 0
    follow_request "$same"
  fi
  mkdir -p "$QUEUE/$PROJECT"
  # The name carries the moment of asking to the nanosecond: the queue is the files in name order.
  id=$(date +%Y%m%d-%H%M%S-%N)-$tag
  f=$QUEUE/$PROJECT/$id.request
  printf 'project = %s\ncommit = %s\ntag = %s\nclient = %s\nsince = %s\nkeep = %s\nstate = waiting\npipeline =\nrecord =\npid =\n' \
    "$PROJECT" "$sha" "$tag" "${PRIMARY_FACILITATOR_CLIENT:-primary}" "$(date +%s)" "${KEEP:-0}" >"$f.new" && mv -f "$f.new" "$f"
  PROJECT=$PROJECT PIPELINE_REQUEST=$f setsid "$0" serve-request </dev/null >"${f%.request}.log" 2>&1 &
  pid=$!
  [ ! -f "$f" ] || [ -n "$(rq_get pid "$f")" ] || kv_set pid "$pid" "$f"
  if [ "${WAIT:-1}" != 1 ]; then
    say "request $id: commit $tag of $PROJECT waits for a pipeline on the primary. make pipeline-status | pipeline-cancel REQUEST=$id; asking again for the same commit joins it"
    return
  fi
  follow_request "$f"
}

# The request itself, in a session of its own: waits for its turn and for a free pipeline, takes
# it and becomes the run.
cmd_pipeline_serve_request() {
  local f=${PIPELINE_REQUEST:-} sha tag p record first
  [ -n "$f" ] && [ -f "$f" ] || die "serve-request is started by pipeline-request"
  PROJECT=$(rq_get project "$f")
  sha=$(rq_get commit "$f") tag=$(rq_get tag "$f")
  kv_set pid "$$" "$f"
  while [ -f "$f" ]; do
    # sed reads to the end: a reader that stops early would end this process through the closed pipe.
    first=$(waiting_requests "$PROJECT" | sed -n 1p)
    if [ "$first" = "$f" ]; then
      for p in $(project_pipelines); do
        NAME=$p
        case $(claim_state) in free | abandoned) ;; *) continue ;; esac
        mkdir -p "$PIPELINES/$p/runs"
        record=$PIPELINES/$p/runs/$(date +%Y%m%d-%H%M%S)-$tag
        (claim_take "$sha" "$tag" "$record") || continue
        claim_set pid "$$"
        : >"$record.log"
        kv_set pipeline "$p" "$f"
        kv_set record "$record" "$f"
        kv_set state served "$f"
        # shellcheck disable=SC2093 # deliberate: the request becomes the run (see above)
        NAME=$p REF=$sha KEEP=$(rq_get keep "$f") PROJECT=$PROJECT PIPELINE_RECORD=$record exec "$0" work >>"$record.log" 2>&1
      done
    fi
    sleep 1
  done
}

# commit_of_request — sets SHA and TAG from REF for the commands that are about one commit.
commit_of_request() {
  local dir
  dir=$(expand_home "$(pget checkout)")
  SHA=$(git -C "$dir" rev-parse -q --verify "${REF:-HEAD}^{commit}" 2>/dev/null) || die "REF=${REF:-HEAD} is not a commit in $dir"
  TAG=$(printf '%s' "$SHA" | cut -c1-12)
}

# Follow whatever there is for a commit of the project: the run that is testing it, the request
# that waits for it, or the newest run of it that has ended. What the primary-facilitator command uses.
cmd_pipeline_follow() {
  need_project
  local held f p rec newest=''
  commit_of_request
  held=$(running_for "$SHA")
  if [ -n "$held" ]; then NAME=$held; follow_record "$(claim_get record)" "$(claim_get pid)"; fi
  for f in $(waiting_requests "$PROJECT"); do [ "$(rq_get commit "$f")" != "$SHA" ] || follow_request "$f"; done
  for p in $(project_pipelines); do
    for rec in "$PIPELINES/$p/runs"/*-"$TAG".result; do
      [ -f "$rec" ] || continue
      [ -n "$newest" ] && [ "$(basename "$newest")" \> "$(basename "$rec")" ] || { newest=$rec; NAME=$p; }
    done
  done
  [ -n "$newest" ] || die "no run and no request of commit $TAG of $PROJECT; ask for one: primary-facilitator pipeline request"
  follow_record "${newest%.result}" ''
}

# Stop the run of a commit, or take its request out of the queue. A client may stop only what
# it asked for; the operator on the primary may stop anything.
cmd_pipeline_cancel_commit() {
  need_project
  local held f asker who=${PRIMARY_FACILITATOR_CLIENT:-}
  commit_of_request
  mine() { [ -z "$who" ] || [ "$who" = "$1" ] || die "commit $TAG of $PROJECT was asked for by $1; only that machine, or the operator on the primary, can stop it"; }
  for f in $(waiting_requests "$PROJECT"); do
    [ "$(rq_get commit "$f")" = "$SHA" ] || continue
    mine "$(rq_get client "$f")"
    REQUEST=$(basename "$f" .request)
    cmd_pipeline_cancel
    return
  done
  held=$(running_for "$SHA")
  [ -n "$held" ] || die "no run and no request of commit $TAG of $PROJECT"
  NAME=$held
  asker=$(claim_get client)
  mine "$asker"
  REQUEST=''
  cmd_pipeline_cancel
}

# The pipelines and who holds each, and the requests that wait; with NAME, that pipeline's last runs as well.
cmd_pipeline_status() {
  local f name only=$NAME rec n=0 of=${PIPELINE_PROJECT_ONLY:-}
  if dry; then plan @local "read-only: the claims and the recorded runs under $PIPELINES"; return; fi
  printf '%-14s %-18s %-10s %-13s %-12s %-9s %s\n' PIPELINE PROJECT STATE COMMIT FROM SINCE STEP
  for f in "$PIPELINES"/*.conf; do
    [ -f "$f" ] || continue
    name=$(basename "$f" .conf)
    [ -z "$only" ] || [ "$only" = "$name" ] || continue
    # Asked through the project's own command: only that project's pipelines.
    [ -z "$of" ] || [ "$(conf_get project "$f")" = "$of" ] || continue
    NAME=$name
    case $(claim_state) in
      free) printf '%-14s %-18s %-10s %-13s %-12s %-9s %s\n' "$name" "$(conf_get project "$f")" free - - - - ;;
      *) printf '%-14s %-18s %-10s %-13s %-12s %-9s %s\n' "$name" "$(conf_get project "$f")" "$(claim_state)" "$(claim_get tag)" "$(claim_get client)" "$(ago "$(claim_get since)")" "$(claim_get step)" ;;
    esac
  done
  NAME=$only
  if [ -n "$(waiting_requests "$of")" ]; then
    say
    printf '%-36s %-18s %-13s %-12s %s\n' WAITING PROJECT COMMIT FROM SINCE
    for f in $(waiting_requests "$of"); do
      printf '%-36s %-18s %-13s %-12s %s\n' "$(basename "$f" .request)" "$(rq_get project "$f")" "$(rq_get tag "$f")" "$(rq_get client "$f")" "$(ago "$(rq_get since "$f")")"
    done
  fi
  [ -n "$only" ] || return 0
  [ -f "$PIPELINES/$only.conf" ] || die "no pipeline $only"
  say
  printf '%-30s %-13s %-12s %-13s %8s\n' RUN COMMIT FROM VERDICT SECONDS
  for rec in $(ls -1r "$PIPELINES/$only/runs"/*.result 2>/dev/null | sed -n 1,10p); do
    n=$((n + 1))
    printf '%-30s %-13s %-12s %-13s %8s\n' "$(basename "$rec" .result)" "$(conf_get commit "$rec" | cut -c1-12)" "$(conf_get client "$rec")" \
      "$(conf_get verdict "$rec")" "$(($(conf_get ended "$rec") - $(conf_get started "$rec")))"
  done
  [ "$n" -gt 0 ] || say "(no run of $only has ended yet)"
}

# need_record — sets RECORD to the run named by RUN=, else the newest.
need_record() {
  need_pipeline
  RECORD=$PIPELINES/$NAME/runs/${RUN:-}
  [ -n "${RUN:-}" ] || RECORD=$(latest_record)
  [ -n "$RECORD" ] && [ -f "$RECORD.log" ] || die "no such run of $NAME (make pipeline-status NAME=$NAME lists them)"
}

cmd_pipeline_logs() {
  if dry; then plan @local "read-only: the log of a run of $NAME"; return; fi
  need_record
  cat "$RECORD.log"
}

# Follow the run that holds the pipeline to its end and exit with its code; for a run that has
# ended, print its log and exit with the code it ended with.
cmd_pipeline_wait() {
  if dry; then plan @local "follow the run of $NAME and exit with its code"; return; fi
  need_record
  if [ -z "${RUN:-}" ] && [ "$(claim_state)" = running ] && [ "$(claim_get record)" = "$RECORD" ]; then follow_record "$RECORD" "$(claim_get pid)"; fi
  follow_record "$RECORD" ''
}

cmd_pipeline_cancel() {
  local pid i=0 f
  # REQUEST=<id>: take a request that still waits out of the queue.
  if [ -n "${REQUEST:-}" ]; then
    f=$(find "$QUEUE" -name "$REQUEST.request" 2>/dev/null | sed -n 1p)
    if dry; then plan @local "remove request $REQUEST from the queue and stop its process"; return; fi
    [ -n "$f" ] || die "no request $REQUEST (make pipeline-status lists those that wait)"
    [ "$(rq_get state "$f")" != served ] || die "request $REQUEST is no longer waiting: it is the run on $(rq_get pipeline "$f"); stop that with: make pipeline-cancel NAME=$(rq_get pipeline "$f")"
    pid=$(rq_get pid "$f")
    rm -f "$f" "${f%.request}.log"
    [ -z "$pid" ] || kill -TERM "$pid" 2>/dev/null || true
    say "request $REQUEST is out of the queue"
    return
  fi
  need_pipeline
  if dry; then plan @local "stop the run that holds $NAME, remove its test jobs and its stack, give the pipeline back"; return; fi
  case $(claim_state) in
    free) die "$NAME is free; nothing to cancel" ;;
    kept | abandoned) die "no run is working on $NAME ($(claim_who)); give it back with: make pipeline-release NAME=$NAME" ;;
  esac
  pid=$(claim_get pid)
  [ -n "$pid" ] || die "the run of $NAME is just starting; try again in a moment"
  say "cancelling the run of $NAME ($(claim_who))"
  : >"$(claim_dir)/cancelled"
  # The run is the leader of its own process group: its build, its kubectl and its stage runs go with it.
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  while [ -d "$(claim_dir)" ] && [ "$i" -lt 240 ]; do sleep 1; i=$((i + 1)); done
  [ ! -d "$(claim_dir)" ] || die "the run has not given $NAME back after $i s; see make pipeline-logs NAME=$NAME, then make pipeline-release NAME=$NAME"
  say "$NAME is free"
}

# Give back a pipeline nobody is working on: a kept stack, or a run that is gone.
cmd_pipeline_release() {
  need_pipeline
  local ns=primary-facilitator-$PROJECT-$NAME
  if dry; then plan @local "kubectl delete, in $ns, what a run left; remove the claim on $NAME"; return; fi
  case $(claim_state) in
    free) say "$NAME is free already"; return ;;
    running) die "a run is working on $NAME ($(claim_who)); stop it with: make pipeline-cancel NAME=$NAME" ;;
  esac
  say "giving $NAME back ($(claim_who))"
  clear_stack "$ns" || warn "what was left in $ns could not be removed; see: kubectl -n $ns get all"
  open_nodes
  rm -rf "$(claim_dir)"
  say "$NAME is free"
}

cmd_pipeline_remove() {
  need_pipeline
  local vars=$PIPELINES/$NAME.tfvars.json state=$PIPELINES/$NAME.tfstate
  if dry; then
    [ ! -s "$state" ] || plan @local "terraform -chdir=$MODULE destroy -state=$state -var-file=$vars"
    plan @local "rm -rf $PIPELINE_CONF $vars $state $PIPELINES/$NAME"
    return
  fi
  [ "$(claim_state)" != running ] || die "a run is working on $NAME ($(claim_who)); stop it first: make pipeline-cancel NAME=$NAME"
  confirm "Remove pipeline $NAME of $PROJECT, its namespace and everything running in it?"
  if [ -s "$state" ]; then
    have terraform || die "terraform is not installed; it is needed to remove what it created"
    open_nodes
    tf destroy -input=false -auto-approve -state="$state" -var-file="$vars"
  fi
  rm -rf "$PIPELINE_CONF" "$vars" "$state" "$state.backup" "${PIPELINES:?}/$NAME" "${PIPELINES:?}/$NAME.claim" "${PIPELINES:?}/$NAME.claim-lock"
  [ -n "$(PROJECT=$PROJECT project_pipelines)" ] || [ -z "$(waiting_requests "$PROJECT")" ] || warn "requests of $PROJECT still wait and no pipeline of it is left: make pipeline-status"
  say "removed $NAME"
}

case ${1:-} in
  plan) cmd_pipeline_plan ;;
  apply) cmd_pipeline_apply ;;
  list) cmd_pipeline_list ;;
  render) cmd_pipeline_render ;;
  run) cmd_pipeline_run ;;
  work) cmd_pipeline_work ;;
  request) cmd_pipeline_request ;;
  serve-request) cmd_pipeline_serve_request ;;
  follow) cmd_pipeline_follow ;;
  cancel-commit) cmd_pipeline_cancel_commit ;;
  status) cmd_pipeline_status ;;
  logs) cmd_pipeline_logs ;;
  wait) cmd_pipeline_wait ;;
  cancel) cmd_pipeline_cancel ;;
  release) cmd_pipeline_release ;;
  remove) cmd_pipeline_remove ;;
  *) die "usage: $0 plan|apply|list|render|run|request|status|logs|wait|cancel|release|remove" ;;
esac
