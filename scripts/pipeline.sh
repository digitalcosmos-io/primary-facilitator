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
    printf '%s\n' "$held" | grep -qx "$name" && continue
    [ -n "${PRIMARY_FACILITATOR_NODES_FILE:-}" ] || printf '%s\n' "$usable" | grep -qx "$name" || continue
    [ -z "$NODES" ] || printf '%s\n' $NODES | grep -qx "$name" || continue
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
  printf '%-14s %-18s %6s %9s %-9s %s\n' PIPELINE PROJECT NODES SERVICES APPLIED DIVISION
  for f in "$PIPELINES"/*.conf; do
    [ -f "$f" ] || continue
    name=$(basename "$f" .conf)
    printf '%-14s %-18s %6s %9s %-9s %s\n' "$name" "$(conf_get project "$f")" "$(grep -c '^node ' "$f")" "$(grep -c '^place ' "$f")" \
      "$([ -s "$PIPELINES/$name.tfstate" ] && echo yes || echo no)" \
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

# One commit through the pipeline: its images, its stack on the nodes of the division, the
# project's test stages against that stack, one verdict, the stack removed.
cmd_pipeline_run() {
  need_pipeline
  need_stack
  local ns=primary-facilitator-$PROJECT-$NAME dir ref sha tag run tree build stages busy=$PIPELINES/$NAME.busy holder rc=0 s kind timeout
  dir=$(expand_home "$(pget checkout)")
  ref=${REF:-HEAD}
  sha=$(git -C "$dir" rev-parse -q --verify "$ref^{commit}" 2>/dev/null) || die "REF=$ref is not a commit in $dir"
  tag=$(printf '%s' "$sha" | cut -c1-12)
  run=$NAME-$tag
  build=$(pget pipeline_build)
  stages=$(pget pipeline_stages)
  timeout=$(pget pipeline_ready_minutes)
  [ -n "$stages" ] || die "the profile names no pipeline_stages (the stages that test against the stack)"
  if dry; then
    plan @local "take $NAME for commit $tag (one commit at a time)"
    [ -z "$build" ] || plan @local "in a clean checkout of $tag: $build   (PRIMARY_FACILITATOR_IMAGE_REPOSITORY=localhost:$(registry_port)/primary-facilitator/$PROJECT PRIMARY_FACILITATOR_IMAGE_TAG=$tag)"
    plan @local "kubectl apply -k $OVERLAY   (the stack of $tag in $ns, each service on its node)"
    plan @local "wait up to ${timeout:-10} min for: $(awk '$1 == "place" { printf "%s ", $2 }' "$PIPELINE_CONF")"
    plan @local "run the stages '$stages' of $tag against the stack, priority land"
    PRIMARY_FACILITATOR_PIPELINE=$NAME PRIMARY_FACILITATOR_PIPELINE_NAMESPACE=$ns DRY_RUN=1 STAGES=$stages STAGE='' REF=$sha PRIORITY=land PROJECT=$PROJECT \
      "$ROOT/scripts/test.sh" run | grep -E 'dry-run|PRIMARY_FACILITATOR_(PIPELINE|SHARD)'
    plan @local "kubectl delete -k $OVERLAY; delete the volume claims left in $ns   (KEEP=1 leaves the stack up)"
    return
  fi
  [ -s "$PIPELINES/$NAME.tfstate" ] || die "$NAME is planned but not applied: make pipeline-apply NAME=$NAME"
  # One commit at a time: the primary is the only place a run starts from, so a file is enough.
  mkdir -p "$PIPELINES"
  if [ -f "$busy" ]; then
    holder=$(cat "$busy")
    if kill -0 "${holder%% *}" 2>/dev/null; then die "$NAME is testing commit ${holder##* } (process ${holder%% *}); one commit at a time"; fi
    warn "$NAME was left taken by a run that is gone (commit ${holder##* }); taking it over"
  fi
  printf '%s %s\n' "$$" "$tag" >"$busy"
  tree=$(mktemp -d)
  finish() {
    local code=$?
    fans_after_work
    if [ "${KEEP:-0}" = 1 ]; then say "[$run] KEEP=1: the stack stays in $ns; remove it with: kubectl delete -k $OVERLAY"
    elif [ -f "$OVERLAY/kustomization.yaml" ]; then
      say "[$run] removing the stack"
      kc delete -k "$OVERLAY" --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1 || warn "[$run] the stack was not removed cleanly; see: kubectl -n $ns get all"
      kc -n "$ns" delete pvc --all --ignore-not-found >/dev/null 2>&1 || true
    fi
    git -C "$dir" worktree remove --force "$tree/src" >/dev/null 2>&1 || true
    rm -rf "$tree" "$busy"
    exit "$code"
  }
  trap finish EXIT
  trap 'exit 130' INT TERM
  fans_for_work

  # The stack and the build come from the commit, never from the working tree.
  git -C "$dir" worktree add --detach "$tree/src" "$sha" >/dev/null 2>&1 || { warn "could not check out $tag"; exit 96; }
  [ -f "$tree/src/$STACK_IN/kustomization.yaml" ] || { warn "commit $tag has no $STACK_IN/kustomization.yaml"; exit 96; }
  if [ -n "$build" ]; then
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
  say "[$run] the stack is up; running: $stages"
  PRIMARY_FACILITATOR_PIPELINE=$NAME PRIMARY_FACILITATOR_PIPELINE_NAMESPACE=$ns STAGES=$stages STAGE='' REF=$sha PRIORITY=land PROJECT=$PROJECT \
    "$ROOT/scripts/test.sh" run || rc=$?
  if [ "$rc" = 0 ]; then say "[$run] PASSED"; else say "[$run] FAILED with exit code $rc"; fi
  exit "$rc"
}

cmd_pipeline_remove() {
  need_pipeline
  local vars=$PIPELINES/$NAME.tfvars.json state=$PIPELINES/$NAME.tfstate
  if dry; then
    [ ! -s "$state" ] || plan @local "terraform -chdir=$MODULE destroy -state=$state -var-file=$vars"
    plan @local "rm -rf $PIPELINE_CONF $vars $state $PIPELINES/$NAME"
    return
  fi
  confirm "Remove pipeline $NAME of $PROJECT, its namespace and everything running in it?"
  if [ -s "$state" ]; then
    have terraform || die "terraform is not installed; it is needed to remove what it created"
    tf destroy -input=false -auto-approve -state="$state" -var-file="$vars"
  fi
  rm -rf "$PIPELINE_CONF" "$vars" "$state" "$state.backup" "${PIPELINES:?}/$NAME"
  say "removed $NAME"
}

case ${1:-} in
  plan) cmd_pipeline_plan ;;
  apply) cmd_pipeline_apply ;;
  list) cmd_pipeline_list ;;
  render) cmd_pipeline_render ;;
  run) cmd_pipeline_run ;;
  remove) cmd_pipeline_remove ;;
  *) die "usage: $0 plan|apply|list|render|run|remove" ;;
esac
