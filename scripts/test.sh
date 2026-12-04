#!/usr/bin/env bash
# Run a project's verification stages as jobs on the cluster: one commit, one stage, one pod.
# Normally run through `make` (see `make help`). Design: docs/implementation-plan.md, stage 7.
# shellcheck disable=SC2034,SC2015  # variables are used inside nested here-documents
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/project.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/project.sh"

DIND_IMAGE=${PRIMARY_FACILITATOR_DIND_IMAGE:-docker:27-dind}
RUN=${RUN:-}

# pick_size STAGE — "label cpus memory": the SIZE= asked for, else the largest size that fits a
# node's free capacity now, else the smallest (the run then queues).
pick_size() {
  local sizes nodes label cpus mem chosen=''
  sizes=$(stage_sizes "$1")
  if [ -n "${SIZE:-}" ]; then
    chosen=$(printf '%s\n' "$sizes" | awk -v l="$SIZE" '$1 == l')
    [ -n "$chosen" ] || die "stage $1 has no size '$SIZE' (it has: $(printf '%s\n' "$sizes" | cut -d' ' -f1 | tr '\n' ' '))"
    printf '%s\n' "$chosen"
    return
  fi
  # On the primary there is no capacity to weigh: the smallest size, unless one was asked for.
  if [ "${ON_PRIMARY:-0}" = 1 ]; then printf '%s\n' "$sizes" | head -n 1; return; fi
  nodes=$(nodes_for_run)
  while read -r label cpus mem; do
    [ "$(printf '%s\n' "$nodes" | fits 4 5 "$cpus" "$mem")" -gt 0 ] && chosen="$label $cpus $mem" || true
  done <<<"$sizes"
  printf '%s\n' "${chosen:-$(printf '%s\n' "$sizes" | head -n 1)}"
}

# Where a job fetches the commit from.
fetch_url() {
  case $(pget pipeline_source) in
    primary) printf 'git://source.primary-facilitator-%s.svc.cluster.local/%s' "$PROJECT" "$PROJECT" ;;
    *) v=$(pget fetch_url); printf '%s' "${v:-$(pget repository)}" ;;
  esac
}

# prefers_affinity STAGE — for a stage that says what it is hungry for (prefers = cpu | disk):
# a preference, not a demand, for the nodes make node-benchmark measured faster at that. The
# fastest gets weight 100, the others in proportion; a node that was not measured gets none.
# With the fastest node full the job still starts elsewhere.
prefers_affinity() {
  local kind key f
  kind=$(pget "stage.$1.prefers")
  case $kind in
    '') return 0 ;;
    cpu) key=cpu_single ;;
    disk) key=disk_sync_write_iops ;;
    *) die "stage.$1.prefers must be cpu or disk, not '$kind'" ;;
  esac
  for f in "$STATE"/nodes/*.benchmark; do
    [ -f "$f" ] || continue
    printf '%s %s\n' "$(basename "$f" .benchmark)" "$(sed -n "s/^$key=//p" "$f")"
  done | awk '$2 > 0 { name[++c] = $1; score[c] = $2; if ($2 > max) max = $2 }
    END {
      if (!max) exit
      print "      affinity:\n        nodeAffinity:\n          preferredDuringSchedulingIgnoredDuringExecution:"
      for (i = 1; i <= c; i++) { w = int(score[i] * 100 / max); if (w < 1) w = 1
        printf "            - {weight: %d, preference: {matchExpressions: [{key: kubernetes.io/hostname, operator: In, values: [\"%s\"]}]}}\n", w, name[i] }
    }'
}

# affinity STAGE — the job's affinity: the nodes the stage prefers, and for the shards of one run
# (GROUP set), a preference for a node no other shard of the run is on, so they spread out.
affinity() {
  local nodes
  nodes=$(prefers_affinity "$1")
  [ -n "$nodes" ] || [ -n "${GROUP:-}" ] || return 0
  if [ -n "$nodes" ]; then printf '%s\n' "$nodes"; else printf '      affinity:\n'; fi
  [ -z "${GROUP:-}" ] || printf '        podAntiAffinity:\n          preferredDuringSchedulingIgnoredDuringExecution:\n            - weight: 100\n              podAffinityTerm: {topologyKey: kubernetes.io/hostname, labelSelector: {matchLabels: {%s/group: "%s"}}}\n' "$LABEL" "$GROUP"
}

# manifest RUN_ID STAGE REF LABEL CPUS MEMORY — the Job for one stage of one commit.
manifest() {
  local id=$1 stage=$2 ref=$3 label=$4 cpus=$5 mem=$6
  local ns=primary-facilitator-$PROJECT image command inner mc mi timeout ttl node_label secret_files='' sid rc rm dc dm registry cache
  image=$(cat "$STATE/images/$PROJECT" 2>/dev/null || true)
  [ -n "$image" ] || die "no runner image for $PROJECT: make image-build image-push"
  # Where the job's own Docker daemon finds images this project put in the cluster registry
  # (make image-mirror): the registry's real address, since that daemon knows no cluster names.
  registry=$(cat "$STATE/primary" 2>/dev/null || true)
  # The cache of the public registry, when the operator runs one: the daemon asks it first and
  # falls back to the public registry by itself.
  cache=$(image_cache_port)
  [ -z "$registry" ] || [ -z "$cache" ] || cache=$registry:$cache
  [ -n "$registry" ] || cache=''
  [ -z "$registry" ] || registry=$registry:$(registry_port)
  command=$(pget "stage.$stage.command")
  inner=$(pget "stage.$stage.inner_docker")
  case $(pget "stage.$stage.prefers") in '' | cpu | disk) ;; *) die "stage.$stage.prefers must be cpu or disk, not '$(pget "stage.$stage.prefers")'" ;; esac
  node_label=$(pget "stage.$stage.node_label")
  timeout=$(pget timeout_minutes)
  ttl=$(setting RUN_TTL_HOURS run_ttl_hours 24)
  mc=$(to_millicpu "$cpus") mi=$(to_mi "$mem")
  for sid in $(secret_ids); do secret_files="$secret_files$sid=$(pget "secret_file.$sid.target") "; done
  # With a private Docker daemon the containers the stage starts run inside the daemon's
  # container, so it gets most of the size; the runner keeps a fifth.
  # The runner still has to hold the clone and the stage's own command: at least 512Mi of the
  # size, or half of a size too small for that.
  if [ "$inner" = 1 ]; then
    rc=$((mc / 5)) rm=$((mi / 5))
    [ "$rm" -ge 512 ] || rm=$((mi / 2 < 512 ? mi / 2 : 512))
    dc=$((mc - rc)) dm=$((mi - rm))
  else rc=$mc rm=$mi; fi
  cat <<YAML
apiVersion: batch/v1
kind: Job
metadata:
  name: $id
  namespace: $ns
  labels: {$LABEL/part: run, $LABEL/project: "$PROJECT", $LABEL/stage: "$stage", $LABEL/size: "$label", $LABEL/client: "${PRIMARY_FACILITATOR_CLIENT:-primary}"$([ -z "${GROUP:-}" ] || printf ', %s/group: "%s"' "$LABEL" "$GROUP")$([ -z "${PRIMARY_FACILITATOR_PIPELINE_RUN:-}" ] || printf ', %s/pipeline-run: "%s"' "$LABEL" "$PRIMARY_FACILITATOR_PIPELINE_RUN")}
  annotations: {$LABEL/ref: "$ref", $LABEL/command: $(printf '%s' "$command" | sed 's/\\/\\\\/g; s/"/\\"/g; s/^/"/; s/$/"/')}
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: $((ttl * 3600))
  template:
    metadata:
      labels: {$LABEL/part: run, $LABEL/project: "$PROJECT", $LABEL/stage: "$stage", $LABEL/run: "$id", $LABEL/size: "$label"$([ -z "${GROUP:-}" ] || printf ', %s/group: "%s"' "$LABEL" "$GROUP")}
      annotations: {$LABEL/command: $(printf '%s' "$command" | sed 's/\\/\\\\/g; s/"/\\"/g; s/^/"/; s/$/"/')}
    spec:
      restartPolicy: Never
      priorityClassName: primary-facilitator-${PRIORITY:-new}
      activeDeadlineSeconds: $((${timeout:-60} * 60))
$(if [ "${ON_PRIMARY:-0}" = 1 ]; then
  # Asked for by the operator: run on the primary itself, for when the lab is off. The primary
  # keeps test pods away with a taint; this one job is allowed past it.
  printf '      nodeSelector:\n        %s/role: primary\n      tolerations:\n        - {key: CriticalAddonsOnly, operator: Exists}\n' "$LABEL"
else
  printf '      nodeSelector:\n        %s/role: test\n' "$LABEL"
  # A test job of a pipeline run stays on the nodes of its pipeline (the mark pipeline-apply
  # put on them) and is let past the taint that closes them to everything else during the run.
  if [ -n "${PRIMARY_FACILITATOR_PIPELINE:-}" ]; then
    printf '        %s/pipeline.%s: "%s"\n      tolerations:\n        - {key: %s/pipeline, operator: Equal, value: "%s", effect: NoSchedule}\n' \
      "$LABEL" "$PRIMARY_FACILITATOR_PIPELINE" "$PROJECT" "$LABEL" "$PRIMARY_FACILITATOR_PIPELINE"
  fi
  [ -z "$node_label" ] || printf '        %s: "%s"\n' "${node_label%%=*}" "${node_label#*=}"
fi)
$(affinity "$stage")
      securityContext: {fsGroup: 10001}
$(if [ "$inner" = 1 ]; then cat <<DIND
      initContainers:
        # A private Docker daemon for this job only. It is a sidecar (restartPolicy: Always):
        # started before the runner, stopped when the runner exits. Reached over a socket in a
        # shared volume, never over the network.
        - name: docker
          image: $DIND_IMAGE
          restartPolicy: Always
          command: ["dockerd", "--host=unix:///primary-facilitator/docker/docker.sock", "--group=10001"$([ -z "$registry" ] || printf ', "--insecure-registry=%s"' "$registry")$([ -z "$cache" ] || printf ', "--registry-mirror=http://%s", "--insecure-registry=%s"' "$cache" "$cache")]
          securityContext: {privileged: true}
          resources:
            requests: {cpu: ${dc}m, memory: ${dm}Mi}
            limits: {memory: ${dm}Mi}
          volumeMounts:
            - {name: docker-socket, mountPath: /primary-facilitator/docker}
            - {name: docker-data, mountPath: /var/lib/docker}
            - {name: work, mountPath: /work}
DIND
fi)
      containers:
        - name: runner
          image: $(if [ "${ON_PRIMARY:-0}" = 1 ]; then printf 'localhost:%s' "$(registry_port)"; else printf '%s' "$REGISTRY_NAME"; fi)/$image
          # The container runtime's default AppArmor profile can refuse a process a signal to
          # its own child (seen with AppArmor 5: \`timeout\` never stops anything, and a test
          # suite that relies on it never ends). The stage runs unprivileged and unconfined.
          securityContext:
            appArmorProfile: {type: Unconfined}
            allowPrivilegeEscalation: false
          env:
            - {name: PRIMARY_FACILITATOR_REPOSITORY, value: "$(fetch_url)"}
            - {name: PRIMARY_FACILITATOR_REF, value: "$ref"}
            - {name: PRIMARY_FACILITATOR_STAGE, value: "$stage"}
            - {name: PRIMARY_FACILITATOR_FETCH_DEPTH, value: "$(v=$(pget fetch_depth); printf '%s' "${v:-1}")"}
            - {name: PRIMARY_FACILITATOR_FETCH_REFS, value: "$(pget fetch_refs)"}
            - {name: PRIMARY_FACILITATOR_COMMAND, valueFrom: {fieldRef: {fieldPath: "metadata.annotations['$LABEL/command']"}}}
            - {name: PRIMARY_FACILITATOR_SECRET_FILES, value: "${secret_files% }"}
            - {name: PRIMARY_FACILITATOR_PROJECT, value: "$PROJECT"}
            - {name: PRIMARY_FACILITATOR_RUNNER_ID, value: "$id"}
            - {name: PRIMARY_FACILITATOR_NODE, valueFrom: {fieldRef: {fieldPath: spec.nodeName}}}
            - {name: PRIMARY_FACILITATOR_SIZE, value: "$label"}
            - {name: PRIMARY_FACILITATOR_IMAGE, value: "$image"}
            - {name: PRIMARY_FACILITATOR_CPUS, value: "$((mc / 1000 > 0 ? mc / 1000 : 1))"}
            - {name: PRIMARY_FACILITATOR_MEMORY_MB, value: "$mi"}
            - {name: PRIMARY_FACILITATOR_REGISTRY, value: "$registry"}
            - {name: PRIMARY_FACILITATOR_SHARD, value: "${SHARD:-1}"}
            - {name: PRIMARY_FACILITATOR_SHARDS, value: "$(v=$(pget "stage.$stage.shards"); printf '%s' "${v:-1}")"}
$([ -z "${PRIMARY_FACILITATOR_PIPELINE_NAMESPACE:-}" ] || printf '            - {name: PRIMARY_FACILITATOR_PIPELINE, value: "%s"}\n            - {name: PRIMARY_FACILITATOR_PIPELINE_NAMESPACE, value: "%s"}\n' "${PRIMARY_FACILITATOR_PIPELINE:-}" "$PRIMARY_FACILITATOR_PIPELINE_NAMESPACE")
$([ "$inner" != 1 ] || printf '            - {name: DOCKER_HOST, value: "unix:///primary-facilitator/docker/docker.sock"}\n')
          envFrom:
            - secretRef: {name: env, optional: true}
          resources:
            requests: {cpu: ${rc}m, memory: ${rm}Mi}
            limits: {memory: ${rm}Mi}
          volumeMounts:
            - {name: work, mountPath: /work}
            - {name: secret-files, mountPath: /primary-facilitator/secret-files, readOnly: true}
$([ "$inner" != 1 ] || printf '            - {name: docker-socket, mountPath: /primary-facilitator/docker}\n')
      volumes:
        - {name: work, emptyDir: {}}
        - name: secret-files
          secret: {secretName: files, optional: true}
$([ "$inner" != 1 ] || printf '        - {name: docker-socket, emptyDir: {}}\n        - {name: docker-data, emptyDir: {}}\n')
YAML
}

# pod_of RUN — the name of the run's pod, or nothing yet.
pod_of() { kc -n "primary-facilitator-$PROJECT" get pods -l "$LABEL/run=$1" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true; }

# follow RUN — wait for the run, streaming its log; returns the stage's exit code
# (or 93 when the run ended without one: evicted, deadline, deleted).
ENDED=''
FACTS=''
# follow RUN — follow_run, then the run's line in the project's record of measurements.
follow() {
  local rc=0
  FACTS=''
  follow_run "$1" || rc=$?
  record_run "$1" "$rc" || true
  return "$rc"
}

# record_run RUN CODE — one line per finished run in config/local/state/benchmarks/<project>/runs.tsv:
# what it reserved, where it ran, how long it waited and ran, and what it really used (the
# "used:" line the job prints at its end). Text, kept for as long as the operator keeps it; the
# summary beside it is written again from it every time.
record_run() {
  local id=$1 rc=$2 dir=$STATE/benchmarks/$PROJECT log=$STATE/runs/$PROJECT/$1.log node stage size cpu mem created started finished used cs peak secs queued result
  [ -n "$FACTS" ] || return 0
  IFS='|' read -r node stage size cpu mem created started finished <<<"$FACTS"
  [ -n "$started" ] && [ -n "$finished" ] || return 0
  secs=$(($(date -d "$finished" +%s) - $(date -d "$started" +%s)))
  queued=$(($(date -d "$started" +%s) - $(date -d "$created" +%s)))
  used=$(grep -a '^\[run-stage\] used: ' "$log" 2>/dev/null | tail -n 1 || true)
  cs=$(printf '%s' "$used" | sed -n 's/.*cpu_seconds=\([0-9]*\).*/\1/p')
  peak=$(printf '%s' "$used" | sed -n 's/.*memory_peak_mb=\([0-9]*\).*/\1/p')
  case "$rc:$ENDED" in 0:*) result=passed ;; *:out-of-memory) result=out-of-memory ;; 93:*) result=no-verdict ;; *) result="exit-$rc" ;; esac
  mkdir -p "$dir"
  [ -s "$dir/runs.tsv" ] || printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\n' >"$dir/runs.tsv"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$finished" "$id" "$stage" "${size:--}" "$node" \
    "$(to_millicpu "$cpu")" "$(to_mi "$mem")" "$queued" "$secs" "$result" "${cs:--}" "${peak:--}" "${PRIMARY_FACILITATOR_CLIENT:-primary}" >>"$dir/runs.tsv"
  benchmark_summary >"$dir/summary.txt.new" && mv -f "$dir/summary.txt.new" "$dir/summary.txt"
}

follow_run() {
  ENDED=''
  local id=$1 ns=primary-facilitator-$PROJECT pod phase reason last='' code state why stuck=0
  while :; do
    pod=$(pod_of "$id")
    phase=$([ -z "$pod" ] || kc -n "$ns" get pod "$pod" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    case $phase in
      Running | Succeeded | Failed) break ;;
    esac
    if [ -n "$pod" ]; then
      reason=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].message}{.status.containerStatuses[*].state.waiting.reason}' 2>/dev/null || true)
      [ "$reason" = "$last" ] || { say "[$id] waiting: ${reason:-starting}"; last=$reason; }
      # An image that cannot be pulled never becomes a verdict: stop after two minutes of it.
      case $reason in
        *ErrImagePull* | *ImagePullBackOff* | *InvalidImageName*)
          stuck=$((stuck + 1))
          if [ "$stuck" -ge 40 ]; then
            say "[$id] the job's image cannot be pulled (is the registry up? make cluster-status); cancelling"
            kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true
            return 93
          fi ;;
        *) stuck=0 ;;
      esac
    fi
    kc -n "$ns" get job "$id" >/dev/null 2>&1 || { say "[$id] the run no longer exists"; return 93; }
    sleep 3
  done
  say "[$id] on $(kc -n "$ns" get pod "$pod" -o jsonpath='{.spec.nodeName}')"
  mkdir -p "$STATE/runs/$PROJECT"
  kc -n "$ns" logs -f "$pod" -c runner 2>/dev/null | tee "$STATE/runs/$PROJECT/$id.log" || true
  while :; do
    state=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.phase}' 2>/dev/null || echo gone)
    case $state in Succeeded | Failed | gone) break ;; esac
    sleep 2
  done
  code=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.containerStatuses[?(@.name=="runner")].state.terminated.exitCode}' 2>/dev/null || true)
  FACTS=$(kc -n "$ns" get pod "$pod" -o go-template='{{.spec.nodeName}}|{{index .metadata.labels "primary-facilitator/stage"}}|{{or (index .metadata.labels "primary-facilitator/size") ""}}|{{range .spec.containers}}{{if eq .name "runner"}}{{.resources.requests.cpu}}|{{.resources.requests.memory}}{{end}}{{end}}|{{.metadata.creationTimestamp}}|{{range .status.containerStatuses}}{{if eq .name "runner"}}{{if .state.terminated}}{{.state.terminated.startedAt}}|{{.state.terminated.finishedAt}}{{end}}{{end}}{{end}}' 2>/dev/null || true)
  why=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.reason} {.status.containerStatuses[*].state.terminated.reason} {.status.initContainerStatuses[*].state.terminated.reason} {.status.initContainerStatuses[*].lastState.terminated.reason}' 2>/dev/null || true)
  # Running out of memory or time is about the size or the limit, not about the code under test.
  # A stage killed from outside could not remove its clone and the inputs placed in it; the pod
  # holding them is removed now rather than a day later. Its log is already kept on the primary.
  case $why in
    *OOMKilled*)
      ENDED=out-of-memory
      say "[$id] ran out of memory at this size"
      kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true
      return 93 ;;
    *DeadlineExceeded*)
      say "[$id] exceeded the stage's time limit (timeout_minutes)"
      kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true
      return 93 ;;
  esac
  if [ -z "$code" ]; then
    say "[$id] ended without an exit code: $(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.reason} {.status.message}' 2>/dev/null || echo 'pod gone')"
    return 93
  fi
  return "$code"
}

# The stages to run, as "wave stage" lines: every stage of a wave has all it needs in earlier
# waves, so the stages of one wave can run side by side.
ordered_stages() {
  local want=${STAGE:-} all done_list='' wave_list s n ok wave=0
  all=$(stages)
  # STAGES="a b" runs just those, in the order their needs allow; a stage they need that is not
  # among them is taken as already passed.
  if [ -n "${STAGES:-}" ]; then
    for s in $STAGES; do printf '%s\n' "$all" | grep -x "$s" >/dev/null || die "no stage '$s' in $PROFILE"; done
    done_list=" $(printf '%s\n' "$all" | grep -vxF "$(printf '%s\n' $STAGES)" | tr '\n' ' ')"
    all=$(printf '%s\n' "$all" | grep -xF "$(printf '%s\n' $STAGES)")
  fi
  if [ -n "$want" ]; then
    printf '%s\n' "$all" | grep -x "$want" >/dev/null || die "no stage '$want' in $PROFILE"
    printf '1 %s\n' "$want"
    return
  fi
  while [ -n "$all" ]; do
    wave=$((wave + 1))
    wave_list=''
    for s in $all; do
      ok=1
      for n in $(pget "stage.$s.needs"); do case " $done_list " in *" $n "*) ;; *) ok=0 ;; esac; done
      [ "$ok" != 1 ] || wave_list="$wave_list $s"
    done
    [ -n "$wave_list" ] || die "the stages' needs form a cycle"
    for s in $wave_list; do
      printf '%s %s\n' "$wave" "$s"
      all=$(printf '%s\n' "$all" | grep -vx "$s" || true)
    done
    done_list="$done_list$wave_list"
  done
}

# result … — one line per run for a program to read, when PRIMARY_FACILITATOR_RESULT_FILE names a file:
# run, stage, commit, size, cpus, memory, node, exit code (empty: not waited for), seconds.
result() {
  [ -n "${PRIMARY_FACILITATOR_RESULT_FILE:-}" ] || return 0
  local node
  node=$(kc -n "primary-facilitator-$PROJECT" get pods -l "$LABEL/run=$1" -o jsonpath='{.items[0].spec.nodeName}' 2>/dev/null || true)
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$node" "$7" "$8" >>"$PRIMARY_FACILITATOR_RESULT_FILE"
}

cmd_test_run() {
  local ref dir sha stage label cpus mem id rc picked order wave waves failed=0 first_rc=0 submitted started larger shards base
  need_project
  case ${PRIORITY:-new} in new | fix | land) ;; *) die "PRIORITY must be new, fix or land" ;; esac
  dir=$(expand_home "$(pget checkout)")
  ref=${REF:-HEAD}
  sha=$(git -C "$dir" rev-parse -q --verify "$ref^{commit}" 2>/dev/null) || die "REF=$ref is not a commit in $dir"
  order=$(ordered_stages) || exit 1
  if [ "${WAIT:-1}" = 1 ]; then fans_for_work; trap fans_after_work EXIT; fi
  waves=$(printf '%s\n' "$order" | tail -n 1 | cut -d' ' -f1)
  for wave in $(seq 1 "$waves"); do
    # Submit every stage of the wave, so they run side by side; then follow each to its verdict.
    submitted=''
    for stage in $(printf '%s\n' "$order" | awk -v w="$wave" '$1 == w { print $2 }'); do
      picked=$(pick_size "$stage") || exit 1
      read -r label cpus mem <<<"$picked"
      { [ -n "$label" ] && [ -n "$cpus" ] && [ -n "$mem" ]; } || die "stage $stage has no usable size"
      # A stage cut into shards runs as that many jobs side by side; each is told which it is.
      shards=$(pget "stage.$stage.shards")
      [[ ${shards:-1} =~ ^[1-9][0-9]*$ ]] || die "stage.$stage.shards must be a number: $shards"
      # The shards of one run share a group id, which is what a caller is given and waits on.
      GROUP=''
      base=$(printf '%s-%s-%s' "$stage" "$(printf '%s' "$sha" | cut -c1-7)" "$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')")
      [ "${shards:-1}" = 1 ] || GROUP=$base
      for SHARD in $(seq 1 "${shards:-1}"); do
        id=$base
        [ -z "$GROUP" ] || id=$base-s$SHARD
        if dry; then
          plan @local "kubectl apply   (wave $wave of $waves, run $id: stage $stage of $(printf '%s' "$sha" | cut -c1-12)$([ "${shards:-1}" = 1 ] || printf ', shard %s of %s' "$SHARD" "$shards") at size $label = $cpus CPU / $mem, priority ${PRIORITY:-new})"
          manifest "$id" "$stage" "$sha" "$label" "$cpus" "$mem" | sed 's/^/    | /'
          continue
        fi
        manifest "$id" "$stage" "$sha" "$label" "$cpus" "$mem" | kc apply -f - >/dev/null
        say "[$id] submitted: stage $stage of $(printf '%s' "$sha" | cut -c1-12)$([ "${shards:-1}" = 1 ] || printf ', shard %s of %s' "$SHARD" "$shards"), size $label ($cpus CPU / $mem), priority ${PRIORITY:-new}"
        if [ "${WAIT:-1}" != 1 ]; then [ -n "$GROUP" ] && [ "$SHARD" != "$shards" ] || result "${GROUP:-$id}" "$stage" "$sha" "$label" "$cpus" "$mem" '' ''; continue; fi
        submitted="$submitted$id $stage $label $cpus $mem $SHARD
"
      done
    done
    started=$(date +%s)
    while read -r id stage label cpus mem SHARD; do
      [ -n "$id" ] || continue
      rc=0
      follow "$id" || rc=$?
      # Out of memory is about the size, not the code: one more try at the next size up, unless
      # the size was asked for by name or there is none larger.
      if [ "$ENDED" = out-of-memory ]; then
        larger=$(stage_sizes "$stage" | awk -v l="$label" 'found { print; exit } $1 == l { found = 1 }')
        if [ -n "$larger" ] && [ -z "${SIZE:-}" ]; then
          result "$id" "$stage" "$sha" "$label" "$cpus" "$mem" "$rc" "$(($(date +%s) - started))"
          read -r label cpus mem <<<"$larger"
          id=$(printf '%s-%s-%s' "$stage" "$(printf '%s' "$sha" | cut -c1-7)" "$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')")
          manifest "$id" "$stage" "$sha" "$label" "$cpus" "$mem" | kc apply -f - >/dev/null
          say "[$id] submitted again at size $label ($cpus CPU / $mem)"
          rc=0
          follow "$id" || rc=$?
        else
          say "[$id] no larger size to try${SIZE:+ (SIZE=$SIZE was asked for)}; raise the stage's memory in the profile"
        fi
      fi
      result "$id" "$stage" "$sha" "$label" "$cpus" "$mem" "$rc" "$(($(date +%s) - started))"
      if [ "$rc" = 0 ]; then say "[$id] PASSED in $(($(date +%s) - started))s"
      else
        say "[$id] FAILED with exit code $rc after $(($(date +%s) - started))s (make test-logs RUN=$id)"
        failed=1
        [ "$first_rc" != 0 ] || first_rc=$rc
      fi
    done <<<"$submitted"
    # A stage that failed stops the stages that need it: later waves are not started.
    if [ "$failed" = 1 ]; then
      [ "$wave" = "$waves" ] || say "not started, because an earlier stage failed: $(printf '%s\n' "$order" | awk -v w="$wave" '$1 > w { printf "%s ", $2 }')"
      exit "$first_rc"
    fi
  done
}

cmd_test_status() {
  local ns
  need_project
  ns=primary-facilitator-$PROJECT
  if dry; then plan @local "kubectl get jobs,pods -n $ns"; return; fi
  local run stage phase node created finished detail waiting size image end state from
  printf '%-34s %-14s %-8s %-10s %-14s %8s  %-12s  %-12s  %s\n' RUN STAGE SIZE STATE NODE SECONDS IMAGE FROM DETAIL
  kc -n "$ns" get pods -l "$LABEL/part=run" --sort-by=.metadata.creationTimestamp -o go-template='{{range .items}}{{index .metadata.labels "primary-facilitator/run"}}|{{index .metadata.labels "primary-facilitator/stage"}}|{{.status.phase}}|{{or .spec.nodeName "-"}}|{{.metadata.creationTimestamp}}|{{range .status.containerStatuses}}{{if eq .name "runner"}}{{if .state.terminated}}{{.state.terminated.finishedAt}}|exit {{.state.terminated.exitCode}}{{end}}{{end}}{{end}}|{{range .status.conditions}}{{if eq .type "PodScheduled"}}{{or .message ""}}{{end}}{{end}}
{{end}}' | while IFS='|' read -r run stage phase node created finished detail waiting; do
    [ -n "$run" ] || continue
    read -r size image < <(kc -n "$ns" get job "$run" -o jsonpath="{.metadata.labels.primary-facilitator/size} {.spec.template.spec.containers[?(@.name=='runner')].image} {.metadata.labels.primary-facilitator/client}" 2>/dev/null || true) || true
    from=${image#* }; [ "$from" != "$image" ] || from=''
    image=${image%% *}
    image=${image##*:}
    end=$( [ -n "$finished" ] && date -d "$finished" +%s 2>/dev/null || date +%s)
    case $phase in Succeeded) state=passed ;; Failed) state=FAILED ;; Pending) state=pending ;; *) state=running ;; esac
    printf '%-34s %-14s %-8s %-10s %-14s %8s  %-12s  %-12s  %s\n' "$run" "$stage" "${size:--}" "$state" "$node" \
      "$((end - $(date -d "$created" +%s)))" "${image:--}" "${from:-primary}" "${detail:-$waiting}"
  done
}

need_run() {
  need_project
  [ -n "$RUN" ] || die "add RUN=<id> (see make test-status)"
}

cmd_test_logs() {
  need_run
  if dry; then plan @local "kubectl logs -n primary-facilitator-$PROJECT -l $LABEL/run=$RUN --all-containers"; return; fi
  # A run cut into shards: each shard's log in turn, under a line naming it.
  local m f
  if [ -n "$(members "$RUN")" ]; then
    for m in $(members "$RUN"); do say "==> $m"; RUN=$m cmd_test_logs; done
    return
  fi
  if [ -z "$(pod_of "$RUN")" ] && [ ! -f "$STATE/runs/$PROJECT/$RUN.log" ] && ls "$STATE/runs/$PROJECT/$RUN"-s*.log >/dev/null 2>&1; then
    for f in "$STATE/runs/$PROJECT/$RUN"-s*.log; do say "==> $(basename "$f" .log)"; cat "$f"; done
    return
  fi
  # The pod is removed a day after the run; its log is kept here from the moment it was followed.
  if [ -n "$(pod_of "$RUN")" ]; then kc -n "primary-facilitator-$PROJECT" logs -l "$LABEL/run=$RUN" -c runner --tail=-1
  elif [ -f "$STATE/runs/$PROJECT/$RUN.log" ]; then cat "$STATE/runs/$PROJECT/$RUN.log"
  else die "no pod and no saved log for run $RUN"; fi
}

# Follow a run that was submitted earlier (detached, or by a command that was interrupted) to its
# end, and exit with the stage's own code.
# members RUN — the jobs of a run cut into shards (RUN is its group id), one per line; nothing for
# a run of one job.
members() { kc -n "primary-facilitator-$PROJECT" get jobs -l "$LABEL/group=$1" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | sort || true; }

cmd_test_wait() {
  local rc=0 m all first_rc=0
  need_run
  if dry; then plan @local "follow run $RUN in primary-facilitator-$PROJECT and exit with its code"; return; fi
  # A run cut into shards: follow every shard; the run passes when all of them pass.
  all=$(members "$RUN")
  if [ -n "$all" ]; then
    for m in $all; do
      rc=0
      follow "$m" || rc=$?
      if [ "$rc" = 0 ]; then say "[$m] PASSED"; else say "[$m] FAILED with exit code $rc"; [ "$first_rc" != 0 ] || first_rc=$rc; fi
    done
    if [ "$first_rc" = 0 ]; then say "[$RUN] PASSED, all $(printf '%s\n' "$all" | wc -l | tr -d ' ') shards"; else say "[$RUN] FAILED with exit code $first_rc"; fi
    exit "$first_rc"
  fi
  if [ -z "$(pod_of "$RUN")" ] && ! kc -n "primary-facilitator-$PROJECT" get job "$RUN" >/dev/null 2>&1; then
    die "no run $RUN here (see make test-status); a finished run is removed a day after it ends, its log stays: make test-logs RUN=$RUN"
  fi
  follow "$RUN" || rc=$?
  if [ "$rc" = 0 ]; then say "[$RUN] PASSED"; else say "[$RUN] FAILED with exit code $rc"; fi
  exit "$rc"
}

cmd_test_cancel() {
  need_run
  if dry; then plan @local "kubectl delete job -n primary-facilitator-$PROJECT $RUN"; return; fi
  if [ -n "$(members "$RUN")" ]; then kc -n "primary-facilitator-$PROJECT" delete job -l "$LABEL/group=$RUN" --wait=false; return; fi
  kc -n "primary-facilitator-$PROJECT" delete job "$RUN" --wait=false
}

cmd_test_queue() {
  if dry; then plan @local "kubectl: free capacity per node, runs per state in every project"; return; fi
  printf '%-16s %10s %10s %10s %10s\n' NODE ALLOC_CPU ALLOC_MEM FREE_CPU FREE_MEM
  node_capacity | awk '{ printf "%-16s %9.1f %8.1fGi %9.1f %8.1fGi\n", $1, $2/1000, $3/1024, $4/1000, $5/1024 }'
  say
  printf '%-20s %8s %8s %8s %8s\n' PROJECT RUNNING PENDING PASSED FAILED
  kc get pods -A -l "$LABEL/part=run" -o go-template='{{range .items}}{{index .metadata.labels "primary-facilitator/project"}} {{.status.phase}}
{{end}}' | awk 'NF == 2 { p[$1]; c[$1, $2]++ }
    END { for (k in p) printf "%-20s %8d %8d %8d %8d\n", k, c[k, "Running"], c[k, "Pending"], c[k, "Succeeded"], c[k, "Failed"] }'
  say
  kc get pods -A -l "$LABEL/part=run" --field-selector=status.phase=Pending -o go-template='{{range .items}}pending {{index .metadata.labels "primary-facilitator/run"}}: {{range .status.conditions}}{{if eq .type "PodScheduled"}}{{or .message "starting"}}{{end}}{{end}}
{{end}}'
}

case ${1:-} in
  run) cmd_test_run ;;
  status) cmd_test_status ;;
  logs) cmd_test_logs ;;
  cancel) cmd_test_cancel ;;
  wait) cmd_test_wait ;;
  queue) cmd_test_queue ;;
  *) die "usage: $0 run|status|logs|cancel|wait|queue" ;;
esac
