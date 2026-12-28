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
# The start of the job's Docker daemon that keeps the stage's containers under its pod. The daemon
# is privileged, and a privileged container on k3s shares the node's cgroup namespace: dockerd
# then made /docker at the root of the node's tree, and every container a stage started ran
# outside the pod's memory limit and CPU share (met: a node reserved to 7 of 8 CPUs at 117% busy,
# a stage's containers using 8504 CPU-seconds against its pod's 51). The image's own dind script
# is not used: in the node's namespace it would move the node's processes. Instead the shell
# moves itself (and so dockerd) into a child of its own cgroup, opens the controllers below it,
# and gives dockerd the sibling "stage" as the parent of every container. Where that cannot be
# done (cgroup v1) the daemon starts as before and says so. Single quotes only: it is put inside
# a YAML string in double quotes. No $$ either: Kubernetes reads $$ in a command as an escaped $
# (met: the shell wrote "$" and stayed where it was), so the move writes 0, the writer itself.
# Kubernetes also marks the container's cgroup to be killed whole when it runs out of memory; with
# the stage's containers inside, one container over the share took dockerd and every other with
# it, and the stage read "Cannot connect to the Docker daemon". The mark is taken off: the kernel
# then kills the largest process alone. Kubernetes gives the container's processes a high
# oom_score_adj (468 seen), which would make dockerd that process: the shell lowers its own to
# Docker's usual -500 before it becomes dockerd, and a container of the stage is chosen first.
# shellcheck disable=SC2016  # expanded by the job's shell, not here
DOCKER_NEST='own=$(sed -n s/^0:://p /proc/self/cgroup); own=${own%/}; parent=; if [ -f /sys/fs/cgroup/cgroup.controllers ] && mkdir -p /sys/fs/cgroup$own/daemon && echo 0 >/sys/fs/cgroup$own/daemon/cgroup.procs; then echo 0 >/sys/fs/cgroup$own/memory.oom.group 2>/dev/null || true; echo -500 >/proc/self/oom_score_adj 2>/dev/null || true; for k in cpuset cpu io memory pids; do echo +$k >/sys/fs/cgroup$own/cgroup.subtree_control 2>/dev/null || true; done; parent=--cgroup-parent=$own/stage; echo primary-facilitator: the stage containers are kept under $own/stage; else echo primary-facilitator: the stage containers could not be kept under this pod and run outside its limits >&2; fi;'
# Where a stage's caches are kept on each node (stage.<name>.cache): the facilitator's own directory.
NODE_CACHE_DIR=/var/lib/primary-facilitator/cache
RUN=${RUN:-}

# pick_size STAGE — choose_size, refused when the size it gives is more than any node the run may
# use offers even with nothing running on it: such a run would wait in the queue for ever (met: a
# run asking 8 CPU / 16Gi of nodes of 7 and 5 CPUs waited 150 hours). Not checked on the primary,
# nor without a cluster to ask.
pick_size() {
  local picked nodes label cpus mem
  picked=$(choose_size "$1") || return 1
  if [ "${ON_PRIMARY:-0}" != 1 ]; then
    primary_takes "$1" || PRIMARY_FACILITATOR_TEST_NODES_ONLY=1
    nodes=$(nodes_for_run)
    if [ -n "$nodes" ]; then
      nodes=$(stage_labelled "$1" "$nodes")
      [ -n "$nodes" ] || die "stage $1 runs only on nodes labelled $(pget "stage.$1.node_label") (its node_label), and no node this run may use carries that label"
    fi
    read -r label cpus mem <<<"$picked"
    if [ -n "$nodes" ] && [ "$(printf '%s\n' "$nodes" | FITS_SLOTS=0 fits 2 3 "$cpus" "$mem")" = 0 ]; then
      die "stage $1 at size $label ($cpus CPU / $mem) fits no node this run may use, even an idle one: $(printf '%s\n' "$nodes" | awk '{ printf "%s%s %g CPU / %.1fGi", (NR > 1 ? ", " : ""), $1, $2 / 1000, $3 / 1024 }'). Give the stage a smaller size in the profile, or a larger node to the cluster"
    fi
  fi
  printf '%s\n' "$picked"
}

# choose_size STAGE — "label cpus memory": the SIZE= asked for, else (size_policy) the largest size that fits a
# node's free capacity now, else the smallest (the run then queues).
choose_size() {
  local sizes nodes label cpus mem policy chosen=''
  sizes=$(stage_sizes "$1")
  if [ -n "${SIZE:-}" ]; then
    chosen=$(printf '%s\n' "$sizes" | awk -v l="$SIZE" '$1 == l')
    [ -n "$chosen" ] || die "stage $1 has no size '$SIZE' (it has: $(printf '%s\n' "$sizes" | cut -d' ' -f1 | tr '\n' ' '))"
    printf '%s\n' "$chosen"
    return
  fi
  # On the primary there is no capacity to weigh: the smallest size, unless one was asked for.
  if [ "${ON_PRIMARY:-0}" = 1 ]; then printf '%s\n' "$sizes" | head -n 1; return; fi
  # size_policy = throughput: while another run waits for a node, take the smallest size so more
  # runs fit at once; with none waiting, the largest that fits, as at speed.
  policy=$(setting SIZE_POLICY size_policy speed)
  case $policy in
    speed) ;;
    throughput)
      if [ "$(runs_waiting)" -gt 0 ]; then
        printf 'size_policy throughput: another run waits for a node; stage %s takes its smallest size\n' "$1" >&2
        printf '%s\n' "$sizes" | head -n 1
        return
      fi ;;
    *) die "size_policy must be speed or throughput, not '$policy'" ;;
  esac
  # The primary's room counts only for a job that may run there, as any node's does (node_label).
  primary_takes "$1" || PRIMARY_FACILITATOR_TEST_NODES_ONLY=1
  nodes=$(stage_labelled "$1" "$(nodes_for_run)")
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
      for (i = 1; i <= c; i++) { w = int(score[i] * 100 / max); if (w < 1) w = 1
        printf "            - {weight: %d, preference: {matchExpressions: [{key: kubernetes.io/hostname, operator: In, values: [\"%s\"]}]}}\n", w, name[i] }
    }'
}

# affinity STAGE — the job's affinity: the nodes the stage prefers; for the shards of one run
# (GROUP set), a preference for a node no other shard of the run is on, so they spread out; and,
# when the primary takes tests (PRIMARY_TAKES_TESTS=1), the test nodes or the primary, the test
# nodes first: the primary takes a job when the lab is full rather than as a matter of course,
# even when it is the fastest machine (100 for a test node against at most 100 for speed).
affinity() {
  local nodes required=''
  nodes=$(prefers_affinity "$1")
  if [ "${PRIMARY_TAKES_TESTS:-0}" = 1 ]; then
    required=$(printf '          requiredDuringSchedulingIgnoredDuringExecution:\n            nodeSelectorTerms: [{matchExpressions: [{key: %s/role, operator: In, values: [test, primary]}]}]' "$LABEL")
    nodes=$(printf '            - {weight: 100, preference: {matchExpressions: [{key: %s/role, operator: In, values: [test]}]}}%s' "$LABEL" "${nodes:+
$nodes}")
  fi
  [ -n "$nodes" ] || [ -n "${GROUP:-}" ] || return 0
  printf '      affinity:\n'
  if [ -n "$nodes" ]; then
    printf '        nodeAffinity:\n'
    [ -z "$required" ] || printf '%s\n' "$required"
    printf '          preferredDuringSchedulingIgnoredDuringExecution:\n%s\n' "$nodes"
  fi
  [ -z "${GROUP:-}" ] || printf '        podAntiAffinity:\n          preferredDuringSchedulingIgnoredDuringExecution:\n            - weight: 100\n              podAffinityTerm: {topologyKey: kubernetes.io/hostname, labelSelector: {matchLabels: {%s/group: "%s"}}}\n' "$LABEL" "$GROUP"
}

# ensure_docker_runs — when the operator limits the runs with their own Docker daemon a node takes
# at once (docker_runs_on), every node that takes jobs carries that number as the countable
# resource primary-facilitator/docker-runs, and DOCKER_RUNS=1 makes such a job ask for one of
# it: the scheduler then holds the count, as it holds CPUs and memory, and a job over it waits.
# A node's number is written only when it differs; a node joined later gets it at the next
# submission. Kubernetes keeps such a resource through the node's own status updates.
ensure_docker_runs() {
  local name have want
  DOCKER_RUNS=0
  docker_runs_on || return 0
  [ -f "$KUBECONFIG_FILE" ] || return 0
  DOCKER_RUNS=1
  while read -r name have; do
    [ -n "$name" ] || continue
    want=$(docker_runs_of "$name")
    case $have in *k) have=$((${have%k} * 1000)) ;; '<no value>') have='' ;; esac
    [ "$have" != "$want" ] || continue
    if dry; then plan @local "kubectl patch node $name --subresource=status: $LABEL/docker-runs = $want (runs with their own Docker daemon at once; 1000 = no limit)"; continue; fi
    kc patch node "$name" --subresource=status --type=json \
      -p "[{\"op\":\"add\",\"path\":\"/status/capacity/$LABEL~1docker-runs\",\"value\":\"$want\"}]" >/dev/null ||
      die "could not set $LABEL/docker-runs on node $name"
    say "node $name takes $([ "$want" = 1000 ] && echo 'any number of runs' || echo "at most $want run(s)") with their own Docker daemon at once"
  done < <(kc get nodes -l "$(job_roles)" -o go-template='{{range .items}}{{.metadata.name}} {{index .status.capacity "primary-facilitator/docker-runs"}}{{"\n"}}{{end}}' 2>/dev/null || true)
}

# caller_session / caller_branch — the session and the branch a request comes from, recorded with the
# run so that `stop` can tell whose it is. PRIMARY_FACILITATOR_SESSION (set by the command, empty for
# a client that names none) is final; else this process's own session. A value that is not a plain
# name is taken as none: it goes into a manifest, and a run nobody can claim is refused to everyone.
plain_name() { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._:@/+-]{0,127}$ ]] && printf '%s' "$1" || true; }
caller_session() { plain_name "${PRIMARY_FACILITATOR_SESSION-${PRIMARY_FACILITATOR_RUNNER_ID:-${CLAUDE_CODE_SESSION_ID:-}}}"; }
caller_branch() { plain_name "${PRIMARY_FACILITATOR_BRANCH:-}"; }

# runner_image — the image this request's jobs run in: the one prepared for its own commit
# (PRIMARY_FACILITATOR_RUN_IMAGE, from the command), else the project's last. The project has one file for
# all its branches: a request from a branch with another toolchain rewrote it between the preparation
# and a job, a later wave, a retry or a run submitted again.
runner_image() { printf '%s' "${PRIMARY_FACILITATOR_RUN_IMAGE:-$(cat "$STATE/images/$PROJECT" 2>/dev/null || true)}"; }

# queue_rank — sets RANK for the run about to be submitted: one below the lowest rank still waiting at
# its priority, 999 when nothing waits. The scheduler forgets a run's age at every try that finds no
# room (docs/findings/queue-order.md), so among runs of one priority class the last one tried goes
# last; a rank is a class of its own within the priority's band (runners/k8s/base/priority-classes.yaml)
# and holds the order. Left empty, the run takes the plain class, below every rank: when the ranks
# are used up, when a run without one waits, and when the cluster cannot be asked.
queue_rank() {
  local band=${PRIORITY:-new} base waiting lowest
  RANK=''
  ! dry || return 0
  case $band in new) base=1000 ;; fix) base=2000 ;; land) base=3000 ;; *) return 0 ;; esac
  # Of every project: they share the machines, and so the queue.
  waiting=$(kc get jobs -A -l "$LABEL/part=run" -o go-template='{{range .items}}{{$over := .metadata.deletionTimestamp}}{{range .status.conditions}}{{if and (eq .status "True") (or (eq .type "Complete") (eq .type "Failed"))}}{{$over = "ended"}}{{end}}{{end}}{{if not (or $over .status.ready)}}{{.spec.template.spec.priorityClassName}}
{{end}}{{end}}' 2>/dev/null) || return 0
  lowest=$(awk -v c="primary-facilitator-$band" 'BEGIN { low = 1000 }
    $1 == c { low = 0 }
    index($1, c "-") == 1 { r = substr($1, length(c) + 2); if (r ~ /^[0-9]+$/ && r + 0 < low) low = r + 0 }
    END { print low }' <<<"$waiting")
  [ "$lowest" -gt 1 ] || return 0
  kc apply -f - >/dev/null 2>&1 <<YAML || return 0
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: primary-facilitator-$band-$((lowest - 1))
  labels: {$LABEL/part: queue-rank}
value: $((base + lowest - 1))
preemptionPolicy: Never
description: "A place in the queue of the priority $band: a higher number was submitted earlier."
YAML
  RANK=$((lowest - 1))
}

# manifest RUN_ID STAGE REF LABEL CPUS MEMORY — the Job for one stage of one commit.
manifest() {
  local id=$1 stage=$2 ref=$3 label=$4 cpus=$5 mem=$6
  local ns=primary-facilitator-$PROJECT image command inner mc mi timeout ttl node_label secret_files='' sid rc rm dc dm registry cache caches path i v
  image=$(runner_image)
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
  # A job without a command would end at once with a code that reads as the stage's own.
  [ -n "$command" ] || { say "stage $stage has no command in $PROFILE: nothing was submitted for it"; exit 91; }
  inner=$(pget "stage.$stage.inner_docker")
  # Directories kept on the node between runs of this stage: package manager caches. One host
  # directory per project, stage and path, under the facilitator's own directory on the node.
  caches=$(pget "stage.$stage.cache")
  for path in $caches; do
    case $path in
      / | /work | /work/ | /work/checkout | /work/checkout/ | /primary-facilitator* | *[!A-Za-z0-9._/-]* | [!/]*)
        die "stage.$stage.cache: '$path' must be an absolute path of letters, digits and . _ - /, not /, /work, /work/checkout or /primary-facilitator" ;;
    esac
  done
  case $(pget "stage.$stage.prefers") in '' | cpu | disk) ;; *) die "stage.$stage.prefers must be cpu or disk, not '$(pget "stage.$stage.prefers")'" ;; esac
  node_label=$(pget "stage.$stage.node_label")
  [ -z "$node_label" ] || [[ $node_label =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*=[A-Za-z0-9._-]*$ ]] || die "stage.$stage.node_label must be key=value, as a Kubernetes label: $node_label"
  [[ $label =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || die "a size of stage $stage has a name that is not letters, digits, - or _: $label"
  # A manifest comes with a commit, which a client may have sent: no value of it may close the quotes it is put in.
  for v in "$(fetch_url)" "$(pget fetch_depth)" "$(pget fetch_refs)" "$(for sid in $(stage_secret_ids "$stage"); do pget "secret_file.$sid.target"; done)"; do
    case $v in *[\"\\]*) die "a value of $PROFILE holds a quote or a backslash, which a job cannot be given: $v" ;; esac
  done
  # Whether the primary may take this job too (primary_takes).
  PRIMARY_TAKES_TESTS=0
  ! primary_takes "$stage" || PRIMARY_TAKES_TESTS=1
  # When it may not, the project's own label cannot ask for the primary either.
  if [ "$PRIMARY_TAKES_TESTS" != 1 ] && [ "${ON_PRIMARY:-0}" != 1 ]; then
    case $node_label in "$LABEL/role=test") ;; "$LABEL/role="*) die "stage.$stage.node_label = $node_label: this stage may not run on the primary (primary_schedulable, and primary_privileged_jobs for a stage with inner_docker = 1)" ;; esac
  fi
  # A stage may have its own time limit; without one, the project's.
  timeout=$(pget "stage.$stage.timeout_minutes")
  [ -n "$timeout" ] || timeout=$(pget timeout_minutes)
  [[ ${timeout:-60} =~ ^[1-9][0-9]*$ ]] || die "the time limit of stage $stage must be a number of minutes: $timeout"
  ttl=$(setting RUN_TTL_HOURS run_ttl_hours 24)
  mc=$(to_millicpu "$cpus") mi=$(to_mi "$mem")
  # Only the files meant for this stage are named, and only they are mounted (secret_file.<id>.stages).
  for sid in $(stage_secret_ids "$stage"); do secret_files="$secret_files$sid=$(pget "secret_file.$sid.target") "; done
  # With a private Docker daemon the containers the stage starts run inside the daemon's
  # container (DOCKER_NEST; docs/findings/inner-docker-limits.md), so it gets most of the size;
  # the runner keeps a fifth.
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
  annotations: {$LABEL/ref: "$ref", $LABEL/session: "$(caller_session)", $LABEL/branch: "$(caller_branch)", $LABEL/command: $(printf '%s' "$command" | sed 's/\\/\\\\/g; s/"/\\"/g; s/^/"/; s/$/"/')}
spec:
  # A run lost with its node (evicted by a drain or a reboot, the node gone: the pod carries
  # DisruptionTarget) is started once more; any other end, an exit code of a container
  # included, ends the job at once, as a verdict on the code or the size.
  backoffLimit: 1
  podFailurePolicy:
    rules:
    - action: Count
      onPodConditions: [{type: DisruptionTarget}]
    - action: FailJob
      onExitCodes: {operator: NotIn, values: [0]}
  ttlSecondsAfterFinished: $((ttl * 3600))
  template:
    metadata:
      labels: {$LABEL/part: run, $LABEL/project: "$PROJECT", $LABEL/stage: "$stage", $LABEL/run: "$id", $LABEL/size: "$label"$([ -z "${GROUP:-}" ] || printf ', %s/group: "%s"' "$LABEL" "$GROUP")}
      annotations: {$LABEL/client: "${PRIMARY_FACILITATOR_CLIENT:-primary}", $LABEL/session: "$(caller_session)", $LABEL/branch: "$(caller_branch)", $LABEL/command: $(printf '%s' "$command" | sed 's/\\/\\\\/g; s/"/\\"/g; s/^/"/; s/$/"/')}
    spec:
      restartPolicy: Never
      priorityClassName: primary-facilitator-${PRIORITY:-new}${RANK:+-$RANK}
      activeDeadlineSeconds: $((${timeout:-60} * 60))
$(if [ "${ON_PRIMARY:-0}" = 1 ]; then
  # Asked for by the operator: run on the primary itself, for when the lab is off. The primary
  # keeps test pods away with a taint; this one job is allowed past it.
  printf '      nodeSelector:\n        %s/role: primary\n      tolerations:\n        - {key: CriticalAddonsOnly, operator: Exists}\n' "$LABEL"
else
  # The test nodes; with the primary taking tests, the role is left to the affinity below.
  # A stage's node_label on the role key replaces the role, not repeats it (a key twice is not YAML).
  if [ "$PRIMARY_TAKES_TESTS" != 1 ]; then
    printf '      nodeSelector:\n'
    [ "${node_label%%=*}" = "$LABEL/role" ] || printf '        %s/role: test\n' "$LABEL"
  elif [ -n "$node_label" ]; then printf '      nodeSelector:\n'; fi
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
$([ "$inner" != 1 ] && [ -z "$caches" ] || printf '      initContainers:\n')
$([ -z "$caches" ] || {
  # A host directory is made by the node as root, and a container the stage started may have left
  # files of its own user in it: give all of it to the runner's user before anything uses it.
  printf '        - name: cache-owner\n          image: %s\n          command: ["sh", "-c", "chown -R 10001:10001' "$DIND_IMAGE"
  i=0; for path in $caches; do i=$((i + 1)); printf ' /cache/%s' "$i"; done
  printf ' && chmod 0775'
  i=0; for path in $caches; do i=$((i + 1)); printf ' /cache/%s' "$i"; done
  printf '"]\n          resources:\n            requests: {cpu: 10m, memory: 16Mi}\n            limits: {memory: 32Mi}\n          volumeMounts:\n'
  i=0; for path in $caches; do i=$((i + 1)); printf '            - {name: cache-%s, mountPath: /cache/%s}\n' "$i" "$i"; done
})
$(if [ "$inner" = 1 ]; then cat <<DIND
        # A private Docker daemon for this job only. It is a sidecar (restartPolicy: Always):
        # started before the runner, stopped when the runner exits. Reached over a socket in a
        # shared volume, never over the network.
        - name: docker
          image: $DIND_IMAGE
          restartPolicy: Always
          # The pod's network carries smaller packets than Docker's default of 1500 (the overlay takes
          # its share). A container or a build step in this daemon using 1500 then has its large
          # downloads stall where a path drops what does not fit (met: package downloads from a code
          # host timing out in a build on one node, never on another). Every network of this daemon,
          # the default one and those a compose file makes, uses the pod's own size.
          # The stage's containers are kept inside this container's cgroup, so the pod's limits hold
          # for them (DOCKER_NEST, above).
          command: ["sh", "-c", "$DOCKER_NEST mtu=\$(cat /sys/class/net/eth0/mtu 2>/dev/null || echo 1450); exec dockerd \$parent --host=unix:///primary-facilitator/docker/docker.sock --group=10001 --mtu=\$mtu --default-network-opt=bridge=com.docker.network.driver.mtu=\$mtu$([ -z "$registry" ] || printf ' --insecure-registry=%s' "$registry")$([ -z "$cache" ] || printf ' --registry-mirror=http://%s --insecure-registry=%s' "$cache" "$cache")"]
          securityContext: {privileged: true}
          resources:
            requests: {cpu: ${dc}m, memory: ${dm}Mi$([ "${DOCKER_RUNS:-0}" != 1 ] || printf ', %s/docker-runs: 1' "$LABEL")}
            limits: {memory: ${dm}Mi$([ "${DOCKER_RUNS:-0}" != 1 ] || printf ', %s/docker-runs: 1' "$LABEL")}
          volumeMounts:
            - {name: docker-socket, mountPath: /primary-facilitator/docker}
            - {name: docker-data, mountPath: /var/lib/docker}
            - {name: work, mountPath: /work}
DIND
  # The same caches at the same paths in the daemon, so a container the stage starts can mount them.
  i=0; for path in $caches; do i=$((i + 1)); printf '            - {name: cache-%s, mountPath: %s}\n' "$i" "$path"; done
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
            - {name: PRIMARY_FACILITATOR_RUN_IMAGE, value: "$image"}
            - {name: PRIMARY_FACILITATOR_CPUS, value: "$((mc / 1000 > 0 ? mc / 1000 : 1))"}
            - {name: PRIMARY_FACILITATOR_MEMORY_MB, value: "$mi"}
            - {name: PRIMARY_FACILITATOR_REGISTRY, value: "$registry"}
            - {name: PRIMARY_FACILITATOR_SHARD, value: "${SHARD:-1}"}
            - {name: PRIMARY_FACILITATOR_SHARDS, value: "$(v=$(pget "stage.$stage.shards"); printf '%s' "${v:-1}")"}
$([ -z "${PRIMARY_FACILITATOR_PIPELINE_NAMESPACE:-}" ] || printf '            - {name: PRIMARY_FACILITATOR_PIPELINE, value: "%s"}\n            - {name: PRIMARY_FACILITATOR_PIPELINE_NAMESPACE, value: "%s"}\n' "${PRIMARY_FACILITATOR_PIPELINE:-}" "$PRIMARY_FACILITATOR_PIPELINE_NAMESPACE")
$([ "$inner" != 1 ] || printf '            - {name: DOCKER_HOST, value: "unix:///primary-facilitator/docker/docker.sock"}\n            - {name: PRIMARY_FACILITATOR_DOCKER_CPUS, value: "%s"}\n            - {name: PRIMARY_FACILITATOR_DOCKER_MEMORY_MB, value: "%s"}\n' "$(awk -v m="$dc" 'BEGIN { v = sprintf("%.1f", m / 1000); sub(/\.0$/, "", v); print v }')" "$dm")
          envFrom:
            - secretRef: {name: env, optional: true}
          resources:
            requests: {cpu: ${rc}m, memory: ${rm}Mi}
            limits: {memory: ${rm}Mi}
          volumeMounts:
            - {name: work, mountPath: /work}
            - {name: secret-files, mountPath: /primary-facilitator/secret-files, readOnly: true}
$([ "$inner" != 1 ] || printf '            - {name: docker-socket, mountPath: /primary-facilitator/docker}\n')
$(i=0; for path in $caches; do i=$((i + 1)); printf '            - {name: cache-%s, mountPath: %s}\n' "$i" "$path"; done)
      volumes:
        - {name: work, emptyDir: {}}
        - name: secret-files
$(if [ -n "$secret_files" ]; then
    printf '          secret:\n            secretName: files\n            optional: true\n            items:\n'
    for sid in $secret_files; do printf '              - {key: %s, path: %s}\n' "${sid%%=*}" "${sid%%=*}"; done
  else printf '          emptyDir: {}\n'; fi)
$([ "$inner" != 1 ] || printf '        - {name: docker-socket, emptyDir: {}}\n        - {name: docker-data, emptyDir: {}}\n')
$(i=0; for path in $caches; do i=$((i + 1)); printf '        - {name: cache-%s, hostPath: {path: %s/%s/%s/%s, type: DirectoryOrCreate}}\n' "$i" "$NODE_CACHE_DIR" "$PROJECT" "$stage" "$i"; done)
YAML
}

# pod_of RUN — the name of the run's newest pod (a run lost with its node has a second), or nothing yet.
pod_of() { kc -n "primary-facilitator-$PROJECT" get pods -l "$LABEL/run=$1" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null || true; }

# retry_pod RUN POD — the run's new pod when POD was lost with its node and the job starts the run
# again (podFailurePolicy in the manifest); nothing otherwise. Waits up to a minute for it. An
# evicted pod can be gone already when its follower looks (a drain deletes it): one that is
# gone while its job stands and has another pod is taken as lost too.
retry_pod() {
  local ns=primary-facilitator-$PROJECT i next
  [ "$(pod_state "$ns" "$2")" = gone ] ||
    [ "$(kc -n "$ns" get pod "$2" -o jsonpath='{.status.conditions[?(@.type=="DisruptionTarget")].status}' 2>/dev/null || true)" = True ] || return 0
  for i in $(seq 1 20); do
    [ "$(kc -n "$ns" get job "$1" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" != True ] || return 0
    ! job_gone "$ns" "$1" || return 0
    next=$(pod_of "$1")
    [ -z "$next" ] || [ "$next" = "$2" ] || { printf '%s\n' "$next"; return 0; }
    sleep 3
  done
}

# follow RUN — wait for the run, streaming its log; returns the stage's exit code
# (or 93 when the run ended without one: evicted, deadline, deleted).
ENDED=''
FACTS=''
# follow RUN — follow_run, then the run's line in the project's record of measurements. A run
# that `cancel` stopped ends as cancelled, 130, whatever the cluster made of it: deleted while it
# ran, its runner was killed (exit 137) or its pod was gone (93), and the record and every
# follower called a run stopped on purpose a failure (met: a client cancelled the three stages of
# one commit, and gates was recorded as exit-137).
# A run that `stop` ended is stopped, 97, in the same way; when it was submitted again by the same
# stop, its replacement is followed instead and gives the verdict. FOLLOWED is the run that did.
FOLLOWED=''
follow() {
  local rc=0 by next
  FACTS='' FOLLOWED=$1
  follower_register "$1"
  follow_run "$1" || rc=$?
  if [ "$rc" != 0 ] && by=$(cancelled_by "$1") && [ -n "$by" ]; then
    if stopped_run "$1"; then
      say "[$1] stopped by $by$(stop_reason "$1"): not a verdict on the code"
      ENDED=stopped rc=97
    else
      say "[$1] cancelled by $by: not a verdict on the code"
      ENDED=cancelled rc=130
    fi
  fi
  record_run "$1" "$rc" || true
  if [ "$rc" = 97 ] && next=$(mark_get "$1" next) && [ -n "$next" ]; then
    say "[$1] submitted again as ${next%% *}: following that run"
    rc=0
    follow "${next%% *}" || rc=$?
  fi
  return "$rc"
}

# mark_get RUN KEY — a value of the mark cancel or stop left: "how", "session", "reason", "next".
mark_get() { sed -n "s/^$2 //p" "$(cancelled_file "$1")" 2>/dev/null | head -n 1 || true; }
# stopped_run RUN — whether its mark is one of `stop` (or of the collector), not of `cancel`.
stopped_run() { [ "$(mark_get "$1" how)" = stopped ]; }
stop_reason() { local r; r=$(mark_get "$1" reason); [ -z "$r" ] || printf ' (%s)' "$r"; }
# run_of JOB — the run a job belongs to: a shard's job is its run's id with -s<n>.
run_of() { sed -E 's/-s[0-9]+$//' <<<"$1"; }

# ---- runs nobody follows any more ----------------------------------------------------------------
# Every follower but the primary's own (keep_run) leaves its process id with the run. A run that has
# been followed, still waits for a node, and has had no living follower for abandoned_minutes (less,
# replaced_minutes, when a newer commit of its branch is being tested instead) is
# stopped by the primary's own follower: whoever asked for it went away, and it holds a place in the
# queue. A run that has started is never touched, nor one submitted and left (nobody ever followed it).
followers_dir() { printf '%s/followers/%s/%s' "$STATE" "$PROJECT" "$(run_of "$1")"; }
follower_register() {
  local dir
  [ "${PRIMARY_FACILITATOR_KEEPER:-0}" != 1 ] && [ -z "${PRIMARY_FACILITATOR_PIPELINE:-}" ] || return 0
  dir=$(followers_dir "$1")
  mkdir -p "$dir" 2>/dev/null && : >"$dir/$$" || true
}
# followed_now RUN — whether one of its followers lives. The name is checked too: a process id is
# given to another program sooner or later.
followed_now() {
  local f
  for f in "$(followers_dir "$1")"/*; do
    [ -e "$f" ] && [ -r "/proc/${f##*/}/cmdline" ] || continue
    case $(tr '\0' ' ' 2>/dev/null <"/proc/${f##*/}/cmdline" || true) in *test.sh*) return 0 ;; esac
  done
  return 1
}
# replaced_by RUN — the run that tests a newer commit in place of this one, or nothing: the same
# stage, asked for from the same machine and branch, still live, of a commit that contains this one.
replaced_by() {
  local runs client stage sha branch other newer
  runs=$(project_runs 2>/dev/null) || return 0
  IFS='|' read -r _ _ client _ _ stage _ sha branch _ < <(awk -F'|' -v j="$1" '$1 == j' <<<"$runs") || true
  [ -n "${sha:-}" ] && [ -n "${branch:-}" ] || return 0
  while IFS='|' read -r other newer; do
    if git -C "$STATE/sources/$PROJECT" merge-base --is-ancestor "$sha" "$newer" 2>/dev/null; then printf '%s' "$other"; return 0; fi
  done < <(awk -F'|' -v c="$client" -v s="$stage" -v b="$branch" -v r="$sha" '$3 == c && $6 == s && $9 == b && $8 != r && $12 == "" && !seen[$2]++ { print $2 "|" $8 }' <<<"$runs")
}
# collect_abandoned RUN — asked by the primary's own follower while the run waits; stops it when due:
# after abandoned_minutes, or after replaced_minutes when a run of a newer commit takes its place.
ALONE_SINCE=''
collect_abandoned() {
  local jobs j limit short client priority branch alone unit=${ABANDONED_UNIT_SECONDS:-60} next='' why
  [ "${PRIMARY_FACILITATOR_KEEPER:-0}" = 1 ] && [ -d "$(followers_dir "$1")" ] || return 0
  limit=$(setting ABANDONED_MINUTES abandoned_minutes 60)
  [[ $limit =~ ^[0-9]+$ ]] || die "abandoned_minutes must be a number of minutes: $limit"
  short=$(setting REPLACED_MINUTES replaced_minutes 10)
  [[ $short =~ ^[0-9]+$ ]] || die "replaced_minutes must be a number of minutes: $short"
  [ "$limit" -gt 0 ] || return 0
  if followed_now "$1"; then ALONE_SINCE=''; return 0; fi
  ALONE_SINCE=${ALONE_SINCE:-$SECONDS}
  alone=$((SECONDS - ALONE_SINCE))
  why="still waiting and followed by nobody for $limit minutes"
  if [ "$alone" -lt $((limit * unit)) ]; then
    [ "$short" -gt 0 ] && [ "$alone" -ge $((short * unit)) ] || return 0
    next=$(replaced_by "$1")
    [ -n "$next" ] || return 0
    why="still waiting, followed by nobody for $short minutes, and $next tests a newer commit of its branch that contains this one"
  fi
  # Looked at once more, just before: a run that has started, any shard of it, is left to run.
  jobs=$(members "$(run_of "$1")") jobs=${jobs:-$1}
  for j in $jobs; do
    [ "$(kc -n "primary-facilitator-$PROJECT" get pod "$(pod_of "$j")" -o jsonpath='{.status.phase}' 2>/dev/null || true)" = Pending ] || return 0
  done
  say "[$1] $why ($([ -n "$next" ] && echo replaced_minutes || echo abandoned_minutes)): stopping it"
  IFS='|' read -r _ _ client _ priority _ _ _ branch _ < <(project_runs 2>/dev/null | awk -F'|' -v j="$1" '$1 == j') || true
  for j in $jobs; do PRIMARY_FACILITATOR_CLIENT=primary stop_mark "$j" - "$why" '' "${client:--}" "${priority:--}" "${branch:--}"; done
  going_drop "$(run_of "$1")"
  # shellcheck disable=SC2086 # job names
  kc -n "primary-facilitator-$PROJECT" delete job $jobs --wait=false >/dev/null 2>&1 || true
}

# cancelled_file RUN — the mark `cancel` leaves for a job before it deletes it: who asked, and when.
cancelled_file() { printf '%s/cancelled/%s/%s' "$STATE" "$PROJECT" "$1"; }
# cancelled_by RUN — "<who> at <when>" for a job that was cancelled, or nothing.
cancelled_by() { awk 'NR == 1 { print $1 " at " $2; exit }' "$(cancelled_file "$1")" 2>/dev/null || true; }
# ended_line RUN RC [AFTER] — the line that gives a followed run's verdict.
ended_line() {
  if [ "$2" = 0 ]; then say "[$1] PASSED${3:+ in $3}"
  elif [ "$2" = 130 ] && [ "$ENDED" = cancelled ]; then say "[$1] CANCELLED${3:+ after $3}"
  elif [ "$2" = 97 ]; then say "[$1] STOPPED${3:+ after $3}"
  else say "[$1] FAILED with exit code $2${3:+ after $3}"; fi
}

# pod_state NAMESPACE POD — its phase; "gone" only when the cluster answers that there is no
# such pod, and "unreachable" when it does not answer. A cluster that did not answer was read as
# a pod gone (met: k3s restarted on the primary, and two runs that went on to pass were ended
# by their followers with "pod gone", exit 93, and never recorded).
pod_state() {
  local out
  if out=$(kc -n "$1" get pod "$2" -o jsonpath='{.status.phase}' 2>&1); then printf '%s' "${out:-Pending}"
  else case $out in *NotFound* | *"not found"*) printf gone ;; *) printf unreachable ;; esac; fi
}

# job_gone NAMESPACE JOB — true only when the cluster answers that the job does not exist.
job_gone() {
  local out
  ! out=$(kc -n "$1" get job "$2" -o name 2>&1) || return 1
  case $out in *NotFound* | *"not found"*) return 0 ;; *) return 1 ;; esac
}

# queue_words RUN — the run's place in the queue in plain words (scripts/queue.py), or nothing.
queue_words() {
  python3 "$ROOT/scripts/queue.py" --state "$STATE" --kubeconfig "$KUBECONFIG_FILE" --project "$PROJECT" --run "$1" --line 2>/dev/null || true
}

# killed_for_memory RUN — another follower saw it run out of memory and removed its job.
killed_for_memory() {
  [ -e "$STATE/keepers/$PROJECT/$1.oom" ] || return 1
  ENDED='out-of-memory'
  say "[$1] ran out of memory at this size"
}

follow_run() {
  ENDED=''
  local id=$1 retried=${2:-0} ns=primary-facilitator-$PROJECT pod phase reason last='' code state why stuck=0 lost=0 since told=0 looked=$SECONDS words cap began=$SECONDS paused
  # The longest a run may wait for a node (max_queue_minutes; 0: no limit), counted from when
  # this follower began to wait for it.
  cap=$(setting MAX_QUEUE_MINUTES max_queue_minutes 0)
  [[ $cap =~ ^[0-9]+$ ]] || die "max_queue_minutes must be a number of minutes: $cap"
  while :; do
    pod=$(pod_of "$id") reason=''
    phase=$([ -z "$pod" ] || kc -n "$ns" get pod "$pod" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    case $phase in
      Running | Succeeded | Failed) break ;;
    esac
    # A machine switched on while the run waits may be all it waits for.
    if [ $((SECONDS - looked)) -ge "${FOLLOW_LOOK_SECONDS:-60}" ]; then resume_returned; collect_abandoned "$id"; looked=$SECONDS; fi
    if [ -n "$pod" ]; then
      reason=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].message}{.status.containerStatuses[*].state.waiting.reason}' 2>/dev/null || true)
      # The scheduler's reason, and for a run that waits for room the queue in plain words: its
      # place, what it waits behind, where and when it is expected; again every ten minutes.
      if [ "$reason" != "$last" ] || [ $((SECONDS - told)) -ge 600 ]; then
        [ "$reason" = "$last" ] || say "[$id] waiting: ${reason:-starting}"
        case $reason in
          *Insufficient* | *"didn't match"* | *unschedulable*)
            words=$(queue_words "$id")
            [ -z "$words" ] || say "[$id] in the queue: $words"
            # No node of the cluster can ever take it, off or out of scheduling included: it
            # would wait for ever (met: 150 hours). No verdict on the code.
            case $words in
              "can never start"*)
                ENDED='impossible'
                say "[$id] no node of the cluster can ever take this run; cancelling"
                kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true
                return 93 ;;
            esac ;;
        esac
        last=$reason told=$SECONDS
      fi
      if [ "$cap" -gt 0 ] && [ $((SECONDS - began)) -ge $((cap * 60)) ]; then
        ENDED='waited-too-long'
        say "[$id] waited $cap minutes for a node (max_queue_minutes); cancelling"
        kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true
        return 93
      fi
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
    [ -f "$KUBECONFIG_FILE" ] || { say "[$id] this machine no longer has a cluster ($KUBECONFIG_FILE is gone): no verdict"; return 93; }
    # A pod that stands has its job; without one, ask whether the run still exists.
    [ -n "$pod" ] || ! job_gone "$ns" "$id" || { killed_for_memory "$id" || say "[$id] the run no longer exists"; return 93; }
    # While no node has room, one kubectl waits for the pod to be placed: asking four times every
    # three seconds took a quarter of a CPU of the primary per follower (met: 8 followers, 2 CPUs).
    # Not longer than ten seconds: that call does not notice a pod that is deleted.
    paused=$SECONDS
    case ${reason:-} in *"nodes are available"*) kc -n "$ns" wait --for=condition=PodScheduled "pod/$pod" --timeout=10s >/dev/null 2>&1 || true ;; esac
    [ $((SECONDS - paused)) -ge 2 ] || sleep 3
  done
  say "[$id] on $(kc -n "$ns" get pod "$pod" -o jsonpath='{.spec.nodeName}')"
  mkdir -p "$STATE/runs/$PROJECT"
  if [ "$retried" = 1 ]; then kc -n "$ns" logs -f "$pod" -c runner 2>/dev/null | tee -a "$STATE/runs/$PROJECT/$id.log" || true
  else kc -n "$ns" logs -f "$pod" -c runner 2>/dev/null | tee "$STATE/runs/$PROJECT/$id.log" || true; fi
  since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # The log ends when the stage ends, or when the connection to the cluster drops. While the
  # cluster does not answer the run is waited for, up to half an hour; a stage still running
  # when it answers again has its log followed on from where it stopped.
  while :; do
    state=$(pod_state "$ns" "$pod")
    case $state in
      Succeeded | Failed | gone) break ;;
      unreachable)
        lost=$((lost + 1))
        [ "$lost" -ne 1 ] || say "[$id] the cluster does not answer (k3s restarting on the primary?): still following"
        [ "$lost" -lt 360 ] || { say "[$id] the cluster did not answer for half an hour: no verdict"; return 93; }
        sleep 5 ;;
      *)
        [ "$lost" -eq 0 ] || say "[$id] the cluster answers again; the stage is $state"
        lost=0
        if [ -n "$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.containerStatuses[?(@.name=="runner")].state.running.startedAt}' 2>/dev/null || true)" ]; then
          kc -n "$ns" logs -f --since-time="$since" "$pod" -c runner 2>/dev/null | tee -a "$STATE/runs/$PROJECT/$id.log" || true
          since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        fi
        sleep 2 ;;
    esac
  done
  # Lost with its node: the job starts the run once more, and that run is followed instead; the
  # log goes on in the same file.
  if [ "$retried" = 0 ]; then
    local next
    next=$(retry_pod "$id" "$pod")
    if [ -n "$next" ]; then
      say "[$id] lost with its node (pod $pod evicted or gone): started once more as $next"
      follow_run "$id" 1
      return
    fi
  fi
  code=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.containerStatuses[?(@.name=="runner")].state.terminated.exitCode}' 2>/dev/null || true)
  FACTS=$(kc -n "$ns" get pod "$pod" -o go-template='{{.spec.nodeName}}|{{index .metadata.labels "primary-facilitator/stage"}}|{{or (index .metadata.labels "primary-facilitator/size") ""}}|{{range .spec.initContainers}}{{if .restartPolicy}}{{.resources.requests.cpu}}+{{end}}{{end}}{{range .spec.containers}}{{.resources.requests.cpu}}+{{end}}|{{range .spec.initContainers}}{{if .restartPolicy}}{{.resources.requests.memory}}+{{end}}{{end}}{{range .spec.containers}}{{.resources.requests.memory}}+{{end}}|{{.metadata.creationTimestamp}}|{{range .status.containerStatuses}}{{if eq .name "runner"}}{{if .state.terminated}}{{.state.terminated.startedAt}}|{{.state.terminated.finishedAt}}{{end}}{{end}}{{end}}' 2>/dev/null || true)
  why=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.reason} {.status.containerStatuses[*].state.terminated.reason} {.status.initContainerStatuses[*].state.terminated.reason} {.status.initContainerStatuses[*].lastState.terminated.reason}' 2>/dev/null || true)
  # Running out of memory or time is about the size or the limit, not about the code under test.
  # A stage killed from outside could not remove its clone and the inputs placed in it; the pod
  # holding them is removed now rather than a day later. Its log is already kept on the primary.
  case $why in
    *OOMKilled*)
      # Marked before its job goes: another follower may look only then, and the one that submitted
      # the run must still learn that a larger size is worth a try.
      mkdir -p "$STATE/keepers/$PROJECT" && : >"$STATE/keepers/$PROJECT/$id.oom" || true
      ENDED='out-of-memory'
      say "[$id] ran out of memory at this size"
      kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true
      return 93 ;;
    *DeadlineExceeded*)
      say "[$id] exceeded the stage's time limit (stage.<name>.timeout_minutes, or the project's timeout_minutes)"
      kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true
      return 93 ;;
  esac
  if [ -z "$code" ]; then
    ! killed_for_memory "$id" || return 93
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

# ---- one verdict per stage and commit ---------------------------------------------------
# A stage that passed for a commit is not run again for it: the answer is the run that passed.
# Kept as text on the primary, config/local/state/verdicts/<project>/<stage>/<commit>, written
# when a run passes and read before one is started. Only a pass is kept: a red stage is run
# again when asked, since the reason to ask again is usually that something was repaired.
verdict_file() { printf '%s/verdicts/%s/%s/%s' "$STATE" "$PROJECT" "$1" "$2"; }
# verdict_key STAGE — what a verdict was reached with. Another runner image, or the stage
# described differently in the profile, and an earlier verdict no longer answers the question.
verdict_key() {
  printf '%s\n%s\n%s\n%s\n' "${2:-$(runner_image)}" "$(pget "stage.$1.command")" \
    "$(pget "stage.$1.shards")" "$(pget "stage.$1.inner_docker")" | cksum | cut -d' ' -f1
}
# verdict_reuse — whether an earlier verdict may answer this request: not when the call asks for
# a new run (FRESH=1), not for the stages of a pipeline run (they test against that run's own
# stack), and not when the operator turned it off (verdict_reuse = off).
verdict_reuse() {
  local mode
  mode=$(setting VERDICT_REUSE verdict_reuse passed)
  case $mode in passed | off) ;; *) die "verdict_reuse must be passed or off, not '$mode'" ;; esac
  [ "${FRESH:-0}" != 1 ] && [ -z "${PRIMARY_FACILITATOR_PIPELINE:-}" ] && [ "$mode" = passed ]
}
# verdict_known STAGE SHA — the run that passed this stage of this commit, when that still
# holds: reached with the same image and stage, and its log is still here to be read.
verdict_known() {
  local f run
  f=$(verdict_file "$1" "$2")
  [ -f "$f" ] || return 1
  [ "$(conf_get key "$f")" = "$(verdict_key "$1")" ] || return 1
  run=$(conf_get run "$f")
  [ -n "$run" ] || return 1
  [ -f "$STATE/runs/$PROJECT/$run.log" ] || [ -f "$STATE/runs/$PROJECT/$run-s1.log" ] || return 1
  printf '%s' "$run"
}
# verdict_not_reused STAGE SHA — why a pass kept for this stage and commit does not answer this
# request, or nothing when there is none. Said before a run starts: the same stage of the same
# commit passing again was seen in the record many times with nothing to say why (a new runner
# image, a changed stage, --fresh, or a log no longer kept), and each cost a node for minutes.
verdict_not_reused() {
  local f run image now
  f=$(verdict_file "$1" "$2")
  [ -f "$f" ] || return 0
  run=$(conf_get run "$f")
  if [ -n "${PRIMARY_FACILITATOR_PIPELINE:-}" ]; then return 0
  elif [ "${FRESH:-0}" = 1 ]; then printf 'a new run was asked for (FRESH=1, --fresh)'
  elif [ "$(setting VERDICT_REUSE verdict_reuse passed)" = off ]; then printf 'verdict_reuse = off'
  elif [ "$(conf_get key "$f")" != "$(verdict_key "$1")" ]; then
    image=$(conf_get image "$f") now=$(runner_image)
    if [ -n "$image" ] && [ "$image" != "$now" ]; then printf 'it was reached with runner image %s, and this run uses %s' "${image##*:}" "${now##*:}"
    elif [ -n "$image" ]; then printf "the stage's command, shards or inner_docker changed in the profile since"
    else printf "the runner image or the stage changed since (which, a verdict this old does not say)"; fi
  elif [ -z "$run" ] || { [ ! -f "$STATE/runs/$PROJECT/$run.log" ] && [ ! -f "$STATE/runs/$PROJECT/$run-s1.log" ]; }; then
    printf 'its log is no longer kept on the primary'
  else return 0; fi
  printf ' (run %s, %s)' "${run:--}" "$(conf_get ended "$f")"
}

# verdict_record STAGE SHA RUN SIZE JOB — a run passed, with the image its job was submitted with: the
# project's may have been built anew while it ran.
verdict_record() {
  local f image
  [ -z "${PRIMARY_FACILITATOR_PIPELINE:-}" ] || return 0
  f=$(verdict_file "$1" "$2")
  mkdir -p "$(dirname "$f")"
  image=$(kc -n "primary-facilitator-$PROJECT" get job "$5" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)
  image=${image#*/}
  image=${image:-$(runner_image)}
  image=${image:--}
  printf 'run = %s\nkey = %s\nsize = %s\nended = %s\nfrom = %s\nimage = %s\n' "$3" "$(verdict_key "$1" "$image")" "${4:--}" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${PRIMARY_FACILITATOR_CLIENT:-primary}" "$image" >"$f.new.$$" && mv -f "$f.new.$$" "$f"
}

# ---- one run per stage and commit while it is going --------------------------------------
# A request for a stage of a commit that is being run already, with the same image and stage,
# follows that run instead of starting another. Kept next to the verdicts as
# config/local/state/going/<project>/<stage>/<commit>: the run's id, its jobs and its size,
# written at submission; the cluster says whether those jobs are still going.
going_file() { printf '%s/going/%s/%s/%s' "$STATE" "$PROJECT" "$1" "$2"; }
# going_record STAGE SHA RUN SIZE CPUS MEM JOBS…
going_record() {
  local f stage=$1 sha=$2 run=$3 size=$4 cpus=$5 mem=$6
  [ -z "${PRIMARY_FACILITATOR_PIPELINE:-}" ] || return 0
  shift 6
  going_sweep
  f=$(going_file "$stage" "$sha")
  mkdir -p "$(dirname "$f")"
  printf 'run = %s\njobs = %s\nkey = %s\nsize = %s\ncpus = %s\nmemory = %s\n' "$run" "$*" "$(verdict_key "$stage")" "$size" "$cpus" "$mem" >"$f.new" && mv -f "$f.new" "$f"
}
# going_sweep — removes the marks of runs none of whose jobs is still going: ended or gone. A mark
# was kept for ever, read only when the same stage of the same commit was asked for again (met:
# 290 marks on an idle cluster). Only with an answer from the cluster, which is one question for
# the whole project, and only marks older than a minute, so a run just submitted is never swept.
going_sweep() {
  local dir=$STATE/going/$PROJECT going f job keep
  [ -d "$dir" ] || return 0
  going=$(kc -n "primary-facilitator-$PROJECT" get jobs -o go-template='{{range .items}}{{if not (or .status.succeeded .status.failed)}}{{.metadata.name}} {{end}}{{end}}' 2>/dev/null) || return 0
  find "$dir" -type f ! -name '*.new' -mmin +1 2>/dev/null | while read -r f; do
    keep=0
    for job in $(conf_get jobs "$f"); do
      case " $going " in *" $job "*) keep=1 ;; esac
    done
    [ "$keep" = 1 ] || rm -f "$f"
  done
}
# going_drop RUN — a run stopped or cancelled answers no later request: its job may still be there for
# the seconds its pod takes to end, and a request in them would have joined a run that is ending.
going_drop() {
  local f
  for f in "$STATE/going/$PROJECT"/*/*; do
    [ -f "$f" ] && [ "$(conf_get run "$f")" = "$1" ] || continue
    rm -f "$f"
  done
}
# going_known STAGE SHA — the run of this stage and commit whose jobs are all still going.
going_known() {
  local f job state
  f=$(going_file "$1" "$2")
  [ -f "$f" ] || return 1
  [ "$(conf_get key "$f")" = "$(verdict_key "$1")" ] || return 1
  [ -n "$(conf_get jobs "$f")" ] || return 1
  for job in $(conf_get jobs "$f"); do
    # A job that is gone, or that has succeeded or failed, is not going.
    state=$(kc -n "primary-facilitator-$PROJECT" get job "$job" -o jsonpath='{.metadata.name}|{.status.succeeded}{.status.failed}' 2>/dev/null) || return 1
    [ "$state" = "$job|" ] || return 1
  done
  conf_get run "$f"
}

# result … — one line per run for a program to read, when PRIMARY_FACILITATOR_RESULT_FILE names a file:
# run, stage, commit, size, cpus, memory, node, exit code (empty: not waited for), seconds, and
# `reused` when the line is an earlier run's verdict and nothing was started.
result() {
  [ -n "${PRIMARY_FACILITATOR_RESULT_FILE:-}" ] || return 0
  local node=''
  # A reused verdict asks nothing of the cluster, which may be off.
  [ "${9:-}" = reused ] || node=$(kc -n "primary-facilitator-$PROJECT" get pods -l "$LABEL/run=$1" -o jsonpath='{.items[0].spec.nodeName}' 2>/dev/null || true)
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$node" "$7" "$8" "${9:-}" >>"$PRIMARY_FACILITATOR_RESULT_FILE"
}

# keep_run RUN — the primary follows every run it submits, apart from whoever asked for it: a
# detached `wait` that saves the logs and records the verdict when the run ends. The command that
# submitted the run follows it too, but it lives in the caller's session: a client whose
# connection dropped left a run that passed with nobody to record it, its verdict missing and its
# logs going with the pods a day later (docs/findings/a-consuming-session-observed.md). Two
# followers record a run once. A pipeline's runs are the pipeline run's own, already detached.
keep_run() {
  local dir=$STATE/keepers/$PROJECT
  [ -z "${PRIMARY_FACILITATOR_PIPELINE:-}" ] || return 0
  if dry; then plan @local "keep $1 on the primary: a follower of its own records the verdict and the logs, whoever else follows"; return 0; fi
  have setsid || { say "[$1] setsid is not installed (package util-linux): only this command follows the run, and its verdict is lost if it stops"; return 0; }
  mkdir -p "$dir"
  # What each follower printed, for a run whose verdict is in doubt, and the profile it read;
  # kept a week.
  find "$dir" \( -name '*.log' -o -name '*.conf' -o -name '*.jobs' -o -name '*.image' -o -name '*.oom' \) -mtime +7 -delete 2>/dev/null || true
  [ ! -d "$STATE/followers/$PROJECT" ] || find "$STATE/followers/$PROJECT" -mindepth 1 -maxdepth 1 -type d -mtime +7 -exec rm -rf {} + 2>/dev/null || true
  # Its own copy of the profile, from the repository's root: a client's request is served from a
  # profile and a tree that are removed when the request ends, long before the run does.
  cp "$PROFILE" "$dir/$1.conf"
  runner_image >"$dir/$1.image"
  # The run's jobs, for `wait`: the cluster drops one that ran out of memory or time, was stopped, or ended a day ago.
  [ $# -lt 3 ] || printf '%s\n' "${@:2}" >"$dir/$1.jobs"
  keeper_start "$1"
}
# keeper_start RUN — its follower, from what keep_run wrote down.
keeper_start() {
  local dir=$STATE/keepers/$PROJECT
  # The whole group is redirected, not the follower alone: the shell that starts it would
  # otherwise keep this command's output open for as long as the run lasts, and a client's
  # connection ends only when that output closes (met: run --detach from a client printed
  # "submitted" and never returned).
  ({ cd "$ROOT" && PROJECT=$PROJECT PRIMARY_FACILITATOR_PROFILE=$dir/$1.conf RUN=$1 PRIMARY_FACILITATOR_KEEPER=1 exec setsid "$ROOT/scripts/test.sh" wait; } </dev/null >>"$dir/$1.log" 2>&1 8>&- &)
}
# keepers_revive — starts the primary's own follower again for each run that lost it: a restart of the
# primary ends them all while the jobs go on, and a run nobody follows leaves no verdict, no record
# and no log. Such a run has a job on the cluster, no line in the record, and no follower among the
# processes. Asked at each submission and each status; one question to the cluster.
keepers_revive() {
  local dir=$STATE/keepers/$PROJECT record=$STATE/benchmarks/$PROJECT/runs.tsv confs jobs alive f run j
  [ -z "${PRIMARY_FACILITATOR_PIPELINE:-}" ] && ! dry && [ -d "$dir" ] && [ -d /proc/self ] && have setsid || return 0
  # Not one of the last minute: its follower may be starting.
  confs=$(find "$dir" -name '*.conf' -mmin +1 -mtime -3 2>/dev/null)
  [ -n "$confs" ] || return 0
  jobs=" $(kc -n "primary-facilitator-$PROJECT" get jobs -l "$LABEL/part=run" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | tr '\n' ' ') "
  [ -n "${jobs// /}" ] || return 0
  alive=" $(for f in /proc/[0-9]*/environ; do
    { tr '\0' '\n' <"$f" | awk '/^PRIMARY_FACILITATOR_KEEPER=1$/ { k = 1 } /^RUN=/ { r = substr($0, 5) } END { if (k && r != "") print r }'; } 2>/dev/null || true
  done | tr '\n' ' ') "
  for f in $confs; do
    run=${f##*/} run=${run%.conf}
    case $alive in *" $run "*) continue ;; esac
    for j in $(cat "$dir/$run.jobs" 2>/dev/null || echo "$run"); do
      case $jobs in *" $j "*) ;; *) continue ;; esac
      ! awk -F'\t' -v r="$j" '$2 == r { f = 1; exit } END { exit !f }' "$record" 2>/dev/null || continue
      say "[$run] had lost its follower on the primary (a restart?): followed again" >&2
      keeper_start "$run"
      break
    done
  done
}

cmd_test_run() {
  local ref dir sha stage label cpus mem id rc picked order wave waves why failed=0 first_rc=0 submitted started larger shards base known killed halted='' sentinels group by f jobs asked_size
  local -A passes=() passed_as=() passed_size=()
  need_project
  case ${PRIORITY:-new} in new | fix | land) ;; *) die "PRIORITY must be new, fix or land" ;; esac
  dir=$(expand_home "$(pget checkout)")
  ref=${REF:-HEAD}
  sha=$(git -C "$dir" rev-parse -q --verify "$ref^{commit}" 2>/dev/null) || die "REF=$ref is not a commit in $dir"
  # Nothing before a job is accepted is a verdict on the code: 95 for a stage there is none of, 91
  # for a stage described wrongly, 96 for one the cluster cannot take.
  order=$(ordered_stages) || exit 95
  # ANSWER_ONLY=1: answer only when every stage asked for has passed for this commit, and
  # otherwise do nothing and say so with 98 (97 is a stopped run). It lets the command answer before it prepares the
  # project on the cluster, which a verdict that already exists does not need.
  if [ "${ANSWER_ONLY:-0}" = 1 ]; then
    verdict_reuse || exit 98
    for stage in $(printf '%s\n' "$order" | cut -d' ' -f2); do verdict_known "$stage" "$sha" >/dev/null || exit 98; done
  elif [ "${WAIT:-1}" = 1 ]; then fans_for_work; trap fans_after_work EXIT; fi
  [ "${ANSWER_ONLY:-0}" = 1 ] || { resume_returned; keepers_revive; ensure_docker_runs; }
  waves=$(printf '%s\n' "$order" | tail -n 1 | cut -d' ' -f1)
  for wave in $(seq 1 "$waves"); do
    # Submit every stage of the wave, so they run side by side; then follow each to its verdict.
    submitted=''
    for stage in $(printf '%s\n' "$order" | awk -v w="$wave" '$1 == w { print $2 }'); do
      # Checked before anything is asked of the cluster: a job without a command would end at
      # once with a code that reads as the stage's own verdict.
      [ -n "$(pget "stage.$stage.command")" ] || { say "stage $stage has no command in $PROFILE: nothing was submitted for it"; exit 91; }
      # This stage of this commit has passed before, with this image and this stage: that is
      # the answer, and no node is taken for it.
      if verdict_reuse && known=$(verdict_known "$stage" "$sha"); then
        if dry; then
          plan @local "nothing (wave $wave of $waves): stage $stage of $(printf '%s' "$sha" | cut -c1-12) passed as run $known on $(conf_get ended "$(verdict_file "$stage" "$sha")"); FRESH=1 starts a new run"
        else
          say "[$known] verdict reused: stage $stage of $(printf '%s' "$sha" | cut -c1-12) passed on $(conf_get ended "$(verdict_file "$stage" "$sha")") (asked for by $(conf_get from "$(verdict_file "$stage" "$sha")")). Nothing was started; FRESH=1 (--fresh) starts a new run, and the log is: make test-logs RUN=$known"
          result "$known" "$stage" "$sha" "$(conf_get size "$(verdict_file "$stage" "$sha")")" '' '' 0 0 reused
        fi
        continue
      fi
      # The same stage of the same commit is running now: follow that run, start nothing.
      if verdict_reuse && known=$(going_known "$stage" "$sha"); then
        if dry; then plan @local "nothing (wave $wave of $waves): stage $stage of $(printf '%s' "$sha" | cut -c1-12) is running as $known, which this request would follow; FRESH=1 starts another"; continue; fi
        f=$(going_file "$stage" "$sha")
        label=$(conf_get size "$f") cpus=$(conf_get cpus "$f") mem=$(conf_get memory "$f")
        say "[$known] joined: stage $stage of $(printf '%s' "$sha" | cut -c1-12) is running already as this run; nothing was started (FRESH=1, --fresh, starts another)"
        if [ "${WAIT:-1}" != 1 ]; then result "$known" "$stage" "$sha" "$label" "$cpus" "$mem" '' ''; continue; fi
        SHARD=1
        for id in $(conf_get jobs "$f"); do
          submitted="$submitted$id $stage $label $cpus $mem $SHARD joined
"
          SHARD=$((SHARD + 1))
        done
        continue
      fi
      why=$(verdict_not_reused "$stage" "$sha")
      [ -z "$why" ] || say "stage $stage of $(printf '%s' "$sha" | cut -c1-12) passed before, and that verdict is not reused: $why"
      picked=$(pick_size "$stage") || exit 96
      read -r label cpus mem <<<"$picked"
      { [ -n "$label" ] && [ -n "$cpus" ] && [ -n "$mem" ]; } || { say "stage $stage has no usable size in $PROFILE: nothing was submitted for it"; exit 91; }
      # A stage cut into shards runs as that many jobs side by side; each is told which it is.
      shards=$(pget "stage.$stage.shards")
      [[ ${shards:-1} =~ ^[1-9][0-9]*$ ]] || { say "stage.$stage.shards must be a number: $shards"; exit 91; }
      shards_stop_on_failure "$stage" || true  # refuses an unknown value before anything is submitted
      # The shards of one run share a group id, which is what a caller is given and waits on.
      GROUP=''
      base=$(printf '%s-%s-%s' "$stage" "$(printf '%s' "$sha" | cut -c1-7)" "$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')")
      [ "${shards:-1}" = 1 ] || GROUP=$base
      jobs=''
      queue_rank
      for SHARD in $(seq 1 "${shards:-1}"); do
        id=$base
        [ -z "$GROUP" ] || id=$base-s$SHARD
        jobs="$jobs $id"
        if dry; then
          plan @local "kubectl apply   (wave $wave of $waves, run $id: stage $stage of $(printf '%s' "$sha" | cut -c1-12)$([ "${shards:-1}" = 1 ] || printf ', shard %s of %s' "$SHARD" "$shards") at size $label = $cpus CPU / $mem, priority ${PRIORITY:-new})"
          manifest "$id" "$stage" "$sha" "$label" "$cpus" "$mem" | sed 's/^/    | /'
          [ "$SHARD" != "${shards:-1}" ] || keep_run "${GROUP:-$id}"
          continue
        fi
        if ! manifest "$id" "$stage" "$sha" "$label" "$cpus" "$mem" | kc apply -f - >/dev/null; then
          # The shards accepted before it would run for nobody.
          for f in $jobs; do kc -n "primary-facilitator-$PROJECT" delete job "$f" --ignore-not-found --wait=false >/dev/null 2>&1 || true; done
          say "[$id] was not accepted by the cluster (the reason is above): not a verdict on the code"
          exit 96
        fi
        [ "$SHARD" != "${shards:-1}" ] || { going_record "$stage" "$sha" "${GROUP:-$id}" "$label" "$cpus" "$mem" $jobs; keep_run "${GROUP:-$id}" $jobs; }
        say "[$id] submitted: stage $stage of $(printf '%s' "$sha" | cut -c1-12)$([ "${shards:-1}" = 1 ] || printf ', shard %s of %s' "$SHARD" "$shards"), size $label ($cpus CPU / $mem), priority ${PRIORITY:-new}"
        if [ "${WAIT:-1}" != 1 ]; then [ -n "$GROUP" ] && [ "$SHARD" != "$shards" ] || result "${GROUP:-$id}" "$stage" "$sha" "$label" "$cpus" "$mem" '' ''; continue; fi
        submitted="$submitted$id $stage $label $cpus $mem $SHARD
"
      done
    done
    started=$(date +%s)
    # A stage that stops at its first red shard: one sentinel per sharded run of the wave.
    sentinels=''
    for group in $(printf '%s\n' "$submitted" | awk '$1 ~ /-s[0-9]+$/ { g = $1; sub(/-s[0-9]+$/, "", g); print g " " $2 }' | sort -u | tr ' ' ':'); do
      shards_stop_on_failure "${group#*:}" || continue
      shard_sentinel "${group%%:*}" &
      sentinels="$sentinels $!"
    done
    while read -r id stage label cpus mem SHARD joined; do
      [ -n "$id" ] || continue
      rc=0
      follow "$id" || rc=$?
      # Stopped and submitted again: the rest is about the run that replaced it.
      asked_size=${SIZE:-}
      if [ "$FOLLOWED" != "$id" ]; then
        read -r id label cpus mem <<<"$(replacement "$id")"
        asked_size=$label
      fi
      if [ "$rc" != 0 ] && by=$(stopped_by "$id" "${id%-s*}") && [ -n "$by" ]; then
        say "[$id] stopped: shard $by of the run failed"
        halted=$id
        continue
      fi
      # A joined run killed for memory is submitted again by whoever started it: follow that one.
      if [ "$ENDED" = out-of-memory ] && [ "$joined" = joined ]; then
        known=''
        for _ in $(seq 1 30); do
          known=$(conf_get jobs "$(going_file "$stage" "$sha")" | cut -d' ' -f"$SHARD")
          [ -n "$known" ] && [ "$known" != "$id" ] && break
          known=''; sleep 2
        done
        if [ -n "$known" ]; then
          f=$(going_file "$stage" "$sha")
          id=$known label=$(conf_get size "$f") cpus=$(conf_get cpus "$f") mem=$(conf_get memory "$f")
          say "[$id] following the run submitted again at size $label"
          rc=0; follow "$id" || rc=$?
        fi
        ENDED=''
      fi
      # Out of memory is about the size, not the code: one more try at the next size up, unless
      # the size was asked for by name or there is none larger.
      if [ "$ENDED" = out-of-memory ]; then
        larger=$(stage_sizes "$stage" | awk -v l="$label" 'found { print; exit } $1 == l { found = 1 }')
        if [ -n "$larger" ] && [ -z "$asked_size" ]; then
          result "$id" "$stage" "$sha" "$label" "$cpus" "$mem" "$rc" "$(($(date +%s) - started))"
          read -r label cpus mem <<<"$larger"
          killed=$id
          id=$(printf '%s-%s-%s' "$stage" "$(printf '%s' "$sha" | cut -c1-7)" "$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')")
          GROUP=''
          [ "$killed" = "$(run_of "$killed")" ] || GROUP=$(run_of "$killed")
          queue_rank
          if ! manifest "$id" "$stage" "$sha" "$label" "$cpus" "$mem" | kc apply -f - >/dev/null; then
            say "[$id] was not accepted by the cluster (the reason is above); [$killed] stays without a verdict"
            id=$killed
          else
            if [ -z "$GROUP" ]; then going_record "$stage" "$sha" "$id" "$label" "$cpus" "$mem" "$id"
            else
              # It takes the killed shard's place in the run, which keeps its id.
              jobs=$(run_jobs "$GROUP" | sed "s/^$killed\$/$id/")
              grep -qx "$id" <<<"$jobs" || jobs="$jobs
$id"
              mkdir -p "$STATE/keepers/$PROJECT"
              printf '%s\n' "$jobs" >"$STATE/keepers/$PROJECT/$GROUP.jobs"
              # shellcheck disable=SC2086 # job names
              going_record "$stage" "$sha" "$GROUP" "$label" "$cpus" "$mem" $jobs
            fi
            keep_run "$id"
            say "[$id] submitted again at size $label ($cpus CPU / $mem)"
            rc=0
            follow "$id" || rc=$?
          fi
        else
          say "[$id] no larger size to try${asked_size:+ (size $asked_size was asked for)}; raise the stage's memory in the profile"
        fi
      fi
      result "$id" "$stage" "$sha" "$label" "$cpus" "$mem" "$rc" "$(($(date +%s) - started))"
      if [ "$rc" = 0 ]; then
        ended_line "$id" 0 "$(($(date +%s) - started))s"
        passes[$stage]=$((${passes[$stage]:-0} + 1)) passed_as[$stage]=$id passed_size[$stage]=$label
      else
        ended_line "$id" "$rc" "$(($(date +%s) - started))s (make test-logs RUN=$id)"
        failed=1
        first_rc=$(weightier "$first_rc" "$rc")
      fi
    done <<<"$submitted"
    # shellcheck disable=SC2086 # process ids
    [ -z "$sentinels" ] || { kill $sentinels 2>/dev/null || true; wait $sentinels 2>/dev/null || true; }
    if [ -n "$halted" ] && [ "$first_rc" = 0 ]; then
      say "[$halted] was stopped for a shard that did not end red: no verdict"
      failed=1 first_rc=93
    fi
    # A stage has passed when every job of it has: one for a stage, all the shards of one cut
    # into shards. That verdict answers the next request for this stage of this commit.
    for stage in "${!passes[@]}"; do
      shards=$(pget "stage.$stage.shards")
      [ "${passes[$stage]}" = "${shards:-1}" ] || continue
      id=${passed_as[$stage]} known=$id
      [ "${shards:-1}" = 1 ] || id=${id%-s*}
      verdict_record "$stage" "$sha" "$id" "${passed_size[$stage]}" "$known" || true
      unset "passes[$stage]"
    done
    # A stage that failed stops the stages that need it: later waves are not started.
    if [ "$failed" = 1 ]; then
      [ "$wave" = "$waves" ] || say "not started, because an earlier stage failed: $(printf '%s\n' "$order" | awk -v w="$wave" '$1 > w { printf "%s ", $2 }')"
      exit "$first_rc"
    fi
  done
}

# used_of RUN — "; used … of …" for a recorded run: CPU seconds, memory peak and the time held
# back by CPU limits (when measured), against what it reserved; nothing for a run not recorded.
used_of() {
  awk -F'\t' -v r="$1" '$2 == r { l = $0 } END {
      if (l == "") exit
      split(l, c, "\t")
      if (c[11] == "-" && c[12] == "-") exit
      printf "; used %s cpu-s, peak %s MB%s, of %g CPU / %s MB reserved", c[11], c[12], (c[15] != "" && c[15] != "-") ? ", throttled " c[15] " s" : "", c[6] / 1000, c[7]
    }' "$STATE/benchmarks/$PROJECT/runs.tsv" 2>/dev/null || true
}

cmd_test_status() {
  local ns
  need_project
  ns=primary-facilitator-$PROJECT
  if dry; then plan @local "kubectl get jobs,pods -n $ns"; return; fi
  keepers_revive
  local run stage phase node created finished detail waiting size image end state from starters priority branch session
  # Who started each run and what it runs in, in one question for the project: a question per run
  # made the table take a minute at 260 runs.
  starters=$(kc -n "$ns" get jobs -l "$LABEL/part=run" -o go-template='{{range .items}}{{.metadata.name}} {{or .spec.template.spec.priorityClassName "-"}} {{or (index .metadata.annotations "primary-facilitator/branch") "-"}} {{or (index .metadata.annotations "primary-facilitator/session") "-"}} {{or (index .metadata.labels "primary-facilitator/size") "-"}} {{or (index .metadata.labels "primary-facilitator/client") "-"}} {{range .spec.template.spec.containers}}{{if eq .name "runner"}}{{.image}}{{end}}{{end}}
{{end}}' 2>/dev/null) || starters=''
  status_line() { # RUN STAGE SIZE STATE NODE SECONDS IMAGE FROM PRIORITY BRANCH SESSION DETAIL
    printf '%-34s %-14s %-8s %-10s %-14s %8s  %-12s  %-12s  %-8s  %-20s  %-36s  %s\n' "$@"
  }
  status_line RUN STAGE SIZE STATE NODE SECONDS IMAGE FROM PRIORITY BRANCH SESSION DETAIL
  stopped_lines "$ns"
  kc -n "$ns" get pods -l "$LABEL/part=run" --sort-by=.metadata.creationTimestamp -o go-template='{{range .items}}{{index .metadata.labels "primary-facilitator/run"}}|{{index .metadata.labels "primary-facilitator/stage"}}|{{.status.phase}}|{{or .spec.nodeName "-"}}|{{.metadata.creationTimestamp}}|{{range .status.containerStatuses}}{{if eq .name "runner"}}{{if .state.terminated}}{{.state.terminated.finishedAt}}|exit {{.state.terminated.exitCode}}{{end}}{{end}}{{end}}|{{range .status.conditions}}{{if eq .type "PodScheduled"}}{{or .message ""}}{{end}}{{end}}
{{end}}' | while IFS='|' read -r run stage phase node created finished detail waiting; do
    [ -n "$run" ] || continue
    read -r priority branch session size from image < <(awk -v r="$run" '$1 == r { $1 = ""; print; exit }' <<<"$starters") || true
    image=${image##*:}
    [ "${from:--}" != - ] || from=primary
    end=$( [ -n "$finished" ] && date -d "$finished" +%s 2>/dev/null || date +%s)
    case $phase in Succeeded) state=passed ;; Failed) state=FAILED ;; Pending) state=pending ;; *) state=running ;; esac
    # Stopped, and its pod not gone yet: listed above.
    [ "$state" = passed ] || ! stopped_run "$run" || continue
    # A run that ended: what it used beside what it reserved, as the primary recorded it.
    case $phase in Succeeded | Failed) detail="$detail$(used_of "$run")" ;; esac
    priority=${priority:--}
    priority=${priority%-[0-9]*}  # its rank in the queue is not its priority
    status_line "$run" "$stage" "${size:--}" "$state" "$node" \
      "$((end - $(date -d "$created" +%s)))" "${image:--}" "$from" "${priority#primary-facilitator-}" "${branch:--}" "${session:--}" "${detail:-$waiting}"
  done
}

# stopped_lines — the runs stopped in the last day, from their marks: their pods are gone with them.
stopped_lines() {
  local f run by at node stage size created finished rest next
  for f in "$(dirname "$(cancelled_file x)")"/*; do
    [ -f "$f" ] && [ -n "$(find "$f" -mtime -1 2>/dev/null)" ] || continue
    run=${f##*/}
    stopped_run "$run" || continue
    read -r by at <"$f" || true
    IFS='|' read -r node stage size rest <<<"$(mark_get "$run" facts)" || true
    IFS='|' read -r _ _ created _ finished <<<"$rest" || true
    next=$(mark_get "$run" next)
    status_line "$run" "${stage:--}" "${size:--}" stopped "${node:--}" \
      "$(($(date -d "${finished:-$at}" +%s) - $(date -d "${created:-$at}" +%s)))" - "$(mark_get "$run" from)" \
      "$(mark_get "$run" priority)" "$(mark_get "$run" branch)" "$(mark_get "$run" session)" \
      "stopped by $by at $at$(stop_reason "$run")${next:+; submitted again as ${next%% *}}"
  done
}

need_run() {
  need_project
  [ -n "$RUN" ] || die "add RUN=<id> (see make test-status)"
  # It becomes a file's name on the primary and part of a selector, and a client chooses it.
  [[ $RUN =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || { say "'$RUN' is not a run's id" >&2; exit 95; }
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
# ---- a sharded run that stops when one shard fails -------------------------------------------
# stage.<name>.on_shard_failure = stop: when one shard ends with a verdict on the code (its own
# exit code, not 90 to 99, not a kill for memory), the shards still going are stopped, so the red
# verdict is given at once instead of after the slowest shard. The default, finish, lets every
# shard run to its end, for a project that wants every failure of the suite in one run.
stopped_file() { printf '%s/stopped/%s/%s' "$STATE" "$PROJECT" "$1"; }
# shards_stop_on_failure STAGE — whether a failing shard of this stage stops the others.
shards_stop_on_failure() {
  case $(pget "stage.$1.on_shard_failure") in
    '' | finish) return 1 ;;
    stop) return 0 ;;
    *) die "stage.$1.on_shard_failure must be stop or finish, not '$(pget "stage.$1.on_shard_failure")'" ;;
  esac
}
# shard_sentinel GROUP — in the background while the shards are followed: the first shard that
# ends red stops the shards still going, and each one stopped is written down, so whoever follows
# it reports it as stopped and not as a failure of its own.
shard_sentinel() {
  local group=$1 ns=primary-facilitator-$PROJECT lines red going name phase code reason disrupted
  mkdir -p "$(dirname "$(stopped_file "$group")")"
  while :; do
    lines=$(kc -n "$ns" get pods -l "$LABEL/group=$group" -o go-template='{{range .items}}{{index .metadata.labels "primary-facilitator/run"}} {{.status.phase}} {{range .status.containerStatuses}}{{if eq .name "runner"}}{{if .state.terminated}}{{.state.terminated.exitCode}} {{.state.terminated.reason}}{{end}}{{end}}{{end}}{{range .status.initContainerStatuses}}{{if .state.terminated}}{{if eq .state.terminated.reason "OOMKilled"}} True{{end}}{{end}}{{end}}{{range .status.conditions}}{{if eq .type "DisruptionTarget"}} {{.status}}{{end}}{{end}}
{{end}}' 2>/dev/null) || { sleep 5; continue; }
    red='' going=''
    while read -r name phase code reason disrupted; do
      [ -n "$name" ] && [[ ${disrupted:-} != *True* ]] || continue
      case $phase in
        Succeeded | Failed)
          # A verdict on the code: the stage's own code, not the cluster's 90 to 99, not a kill.
          if [[ $code =~ ^[1-9][0-9]*$ ]] && [ "$reason" != OOMKilled ] && { [ "$code" -lt 90 ] || [ "$code" -gt 99 ]; }; then red=$name; fi ;;
        *) going="$going $name" ;;
      esac
    done <<<"$lines"
    if [ -n "$red" ]; then
      for name in $going; do
        printf '%s %s\n' "$name" "$red" >>"$(stopped_file "$group")"
        kc -n "$ns" delete job "$name" --wait=false >/dev/null 2>&1 || true
      done
      return 0
    fi
    [ -n "$going" ] || return 0
    sleep 5
  done
}
# stopped_by RUN GROUP — the shard whose failure stopped this one, or nothing.
stopped_by() { awk -v r="$1" '$1 == r { print $2; exit }' "$(stopped_file "$2")" 2>/dev/null || true; }

# members RUN — the jobs of a run cut into shards (RUN is its group id), one per line; nothing for
# a run of one job.
members() { kc -n "primary-facilitator-$PROJECT" get jobs -l "$LABEL/group=$1" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | sort || true; }

# verdict_of_wait RUN JOB — a run that was submitted and left (WAIT=0) passed while being
# followed: keep its verdict too. The stage, the size and the commit are read from the job.
verdict_of_wait() {
  local facts stage size sha
  # Nothing here may change the exit code of the wait: the run has its verdict already. (It did:
  # `read` answers 1 for a last line without a newline, which is what a go-template prints, and
  # under set -e that ended a passed wait with 1.)
  facts=$(kc -n "primary-facilitator-$PROJECT" get job "$2" -o go-template='{{index .metadata.labels "primary-facilitator/stage"}}|{{or (index .metadata.labels "primary-facilitator/size") ""}}|{{index .metadata.annotations "primary-facilitator/ref"}}' 2>/dev/null) || return 0
  IFS='|' read -r stage size sha <<<"$facts" || true
  [ -n "$stage" ] && [ ${#sha} = 40 ] || return 0
  verdict_record "$stage" "$sha" "$1" "$size" "$2" || true
}

# weightier A B — of the ends of two shards the one that is the run's: a red verdict, then a stop or cancel, then none, then a pass.
weightier() {
  awk -v a="$1" -v b="$2" 'function w(c) { return c == 0 ? 0 : (c == 130 || c == 97) ? 2 : (c >= 90 && c <= 99) ? 1 : 3 } BEGIN { print (w(b) > w(a)) ? b : a }'
}
# run_jobs RUN — the jobs of a run cut into shards, as written at its submission; without that, those the cluster has.
run_jobs() { cat "$STATE/keepers/$PROJECT/$1.jobs" 2>/dev/null || members "$1"; }
cmd_test_wait() {
  local rc=0 m all first_rc=0 stage='' sentinel='' by next last='' halted='' ns
  need_run
  if dry; then plan @local "follow run $RUN in primary-facilitator-$PROJECT and exit with its code"; return; fi
  ns=primary-facilitator-$PROJECT
  # Stopped and submitted again: the replacement is what is waited for.
  while next=$(run_replaced "$RUN") && [ -n "$next" ]; do
    say "[$RUN] stopped and submitted again as $next: following that run"
    RUN=$next
  done
  # A run cut into shards: follow every shard; the run passes when all of them pass.
  all=$(run_jobs "$RUN")
  if [ -n "$all" ]; then
    stage=$(kc -n "primary-facilitator-$PROJECT" get job "${all%%[[:space:]]*}" -o go-template='{{index .metadata.labels "primary-facilitator/stage"}}' 2>/dev/null || true)
    if [ -n "$stage" ] && shards_stop_on_failure "$stage"; then shard_sentinel "$RUN" & sentinel=$!; fi
    for m in $all; do
      rc=0
      if job_gone "$ns" "$m" && [ -z "$(pod_of "$m")" ]; then
        # Ended, and its job dropped: what the primary kept of it.
        last=$m
        if by=$(stopped_by "$m" "$RUN") && [ -n "$by" ]; then say "[$m] stopped: shard $by of the run failed"; halted=$m; continue; fi
        by=$(gone_end "$m")
        rc=${by%% *}
        say "[$m] ${by#* }"
        first_rc=$(weightier "$first_rc" "$rc")
        continue
      fi
      follow "$m" || rc=$?
      m=$FOLLOWED last=$FOLLOWED
      if [ "$rc" != 0 ] && by=$(stopped_by "$m" "$(run_of "$m")") && [ -n "$by" ]; then say "[$m] stopped: shard $by of the run failed"; halted=$m; continue; fi
      ended_line "$m" "$rc"
      first_rc=$(weightier "$first_rc" "$rc")
    done
    [ -z "$sentinel" ] || { kill "$sentinel" 2>/dev/null || true; wait "$sentinel" 2>/dev/null || true; }
    [ -z "$halted" ] || [ "$first_rc" != 0 ] || { say "[$halted] was stopped for a shard that did not end red: no verdict"; first_rc=93; }
    # Replaced while it was followed: the verdict is the replacement's.
    RUN=$(run_of "$last")
    if [ "$first_rc" = 0 ]; then
      say "[$RUN] PASSED, all $(printf '%s\n' "$all" | wc -l | tr -d ' ') shards"
      verdict_of_wait "$RUN" "$last" || true
    else ENDED=$([ "$first_rc" = 130 ] && echo cancelled || true); ended_line "$RUN" "$first_rc"; fi
    exit "$first_rc"
  fi
  if [ -z "$(pod_of "$RUN")" ] && job_gone "$ns" "$RUN"; then
    gone_run "$RUN"
  fi
  follow "$RUN" || rc=$?
  RUN=$FOLLOWED
  ended_line "$RUN" "$rc"
  # A shard, or its retry at a larger size, is not the stage.
  [ "$rc" != 0 ] || [[ $(kc -n "$ns" get job "$RUN" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="PRIMARY_FACILITATOR_SHARDS")].value}' 2>/dev/null || true) =~ ^([2-9]|[1-9][0-9]+)$ ]] || verdict_of_wait "$RUN" "$RUN" || true
  exit "$rc"
}

# gone_end RUN — "<code> <how>" for one job the cluster no longer has, from what the primary kept:
# the mark of whoever cancelled it, its line among the recorded runs, the last line of its kept
# log; "93 unknown" when none of these is there.
gone_end() {
  local by line result code log=$STATE/runs/$PROJECT/$1.log
  by=$(cancelled_by "$1")
  if [ -n "$by" ] && stopped_run "$1"; then printf '97 stopped by %s%s\n' "$by" "$(stop_reason "$1")"; return; fi
  if [ -n "$by" ]; then printf '130 cancelled by %s\n' "$by"; return; fi
  line=$(awk -F'\t' -v r="$1" '$2 == r { l = $1 " " $10 } END { print l }' "$STATE/benchmarks/$PROJECT/runs.tsv" 2>/dev/null || true)
  if [ -n "$line" ]; then
    result=${line#* }
    # As a follower ends it: out of memory is about the size, not the code, so no verdict (93).
    case $result in
      passed) code=0 ;;
      cancelled) code=130 ;;
      stopped) code=97 ;;
      exit-[0-9]*) code=${result#exit-} ;;
      *) code=93 ;;
    esac
    printf '%s ended at %s, %s, as the primary recorded it\n' "$code" "${line%% *}" "$result"
    return
  fi
  code=$(sed -n 's/^\[run-stage\] stage .* finished with exit code \([0-9][0-9]*\)$/\1/p' "$log" 2>/dev/null | tail -n 1 || true)
  if [ -n "$code" ]; then printf '%s ended with exit code %s, as its kept log says\n' "$code" "$code"; return; fi
  printf '93 unknown\n'
}

# gone_run RUN — the end of a run the cluster no longer has, from what the primary kept (gone_end);
# for a run cut into shards, from what was kept of each shard (<RUN>-s1, -s2 …): a red verdict
# of one shard first, then a cancel, then no verdict; passed when every shard passed. Exits with
# that code. A run the cluster once accepted never just disappears: with nothing kept the answer
# is 93, no verdict, with the reason. "No run here" was read by a client as a red check on a
# change that was fine (met: two runs cancelled while they waited, before a cancel was marked).
gone_run() {
  local end code how shards shard red='' cancelled='' none='' n=0
  end=$(gone_end "$1")
  code=${end%% *} how=${end#* }
  if [ "$how" != unknown ]; then
    case $how in
      cancelled* | "stopped by"*) say "[$1] $how: not a verdict on the code" ;;
      *) say "[$1] $how; the run itself is removed a day after it ends, its log stays: make test-logs RUN=$1" ;;
    esac
    ENDED=$([ "$code" = 130 ] && echo cancelled || true) ended_line "$1" "$code"
    exit "$code"
  fi
  shards=$( { ls "$(dirname "$(cancelled_file x)")" 2>/dev/null || true
              awk -F'\t' 'NR > 1 { print $2 }' "$STATE/benchmarks/$PROJECT/runs.tsv" 2>/dev/null || true
              ls "$STATE/runs/$PROJECT" 2>/dev/null | sed 's/\.log$//' || true; } | grep -E "^$1-s[0-9]+\$" | awk -F'-s' '{ print $NF, $0 }' | sort -n -u | cut -d' ' -f2 || true)
  if [ -n "$shards" ]; then
    for shard in $shards; do
      n=$((n + 1))
      end=$(gone_end "$shard")
      code=${end%% *} how=${end#* }
      say "[$shard] $how"
      case $code in
        0) ;;
        130 | 97) cancelled=${cancelled:-$code} ;;
        9[0-9]) none=${none:-$code} ;;
        *) red=${red:-$code} ;;
      esac
    done
    # A shard the primary kept nothing of did not pass: the stage's name is the id without commit and number.
    code=$(pget "stage.${1%-*-*}.shards")
    if [[ $code =~ ^[0-9]+$ ]] && [ "$n" -lt "$code" ]; then none=${none:-93}; say "[$1] only $n of its $code shards are known"; fi
    code=${red:-${cancelled:-${none:-0}}}
    if [ "$code" = 0 ]; then say "[$1] PASSED, all $n shards, as the primary kept them"
    else ENDED=$([ "$code" = 130 ] && echo cancelled || true) ended_line "$1" "$code"; fi
    exit "$code"
  fi
  say "[$1] the cluster no longer has this run and the primary kept no end of it (no cancel mark, no record, no log): not a verdict on the code"
  exit 93
}

# A cancelled run is marked first, each of its jobs, so that whoever follows it reports it as
# cancelled and not as failed; the marks are kept a week.
# cancel_facts JOB NOW — one "facts …" line in the form of FACTS, from the job and its pod: the end
# is the cancel; a run that never started ran no seconds.
cancel_facts() {
  local ns=primary-facilitator-$PROJECT facts pod node='' started=''
  facts=$(kc -n "$ns" get job "$1" -o go-template='{{index .metadata.labels "primary-facilitator/stage"}}|{{or (index .metadata.labels "primary-facilitator/size") ""}}|{{range .spec.template.spec.initContainers}}{{if .restartPolicy}}{{.resources.requests.cpu}}+{{end}}{{end}}{{range .spec.template.spec.containers}}{{.resources.requests.cpu}}+{{end}}|{{range .spec.template.spec.initContainers}}{{if .restartPolicy}}{{.resources.requests.memory}}+{{end}}{{end}}{{range .spec.template.spec.containers}}{{.resources.requests.memory}}+{{end}}|{{.metadata.creationTimestamp}}' 2>/dev/null) || return 0
  [ -n "${facts%%|*}" ] || return 0
  pod=$(pod_of "$1")
  if [ -n "$pod" ]; then
    node=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.spec.nodeName}' 2>/dev/null || true)
    started=$(kc -n "$ns" get pod "$pod" -o jsonpath='{.status.containerStatuses[?(@.name=="runner")].state.running.startedAt}' 2>/dev/null || true)
  fi
  printf 'facts %s|%s|%s|%s\n' "${node:--}" "$facts" "${started:-$2}" "$2"
}

cmd_test_cancel() {
  local jobs job dir now
  need_run
  if dry; then plan @local "mark $RUN cancelled under $STATE/cancelled/$PROJECT, then kubectl delete job -n primary-facilitator-$PROJECT $RUN"; return; fi
  jobs=$(members "$RUN")
  dir=$(dirname "$(cancelled_file x)")
  mkdir -p "$dir"
  find "$dir" -type f -mtime +7 -delete 2>/dev/null || true
  going_drop "$RUN"
  for job in ${jobs:-$RUN}; do
    case $(kc -n "primary-facilitator-$PROJECT" get job "$job" -o jsonpath='{.status.conditions[?(@.type=="Complete")].status}{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true) in
      *True*) say "[$job] has ended already: its end stays as it is"; continue ;;
    esac
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    printf '%s %s\n' "${PRIMARY_FACILITATOR_CLIENT:-primary}" "$now" >"$(cancelled_file "$job")"
    # What the record needs of the run, read while it still exists: its follower reads it from the
    # pod once the run has ended, and a cancelled pod is often gone by then, so the run was never
    # recorded and `status` never listed it (met: a client's run cancelled after a minute).
    cancel_facts "$job" "$now" >>"$(cancelled_file "$job")"
  done
  if [ -n "$jobs" ]; then kc -n "primary-facilitator-$PROJECT" delete job -l "$LABEL/group=$RUN" --wait=false; return; fi
  kc -n "primary-facilitator-$PROJECT" delete job "$RUN" --wait=false
}

# ---- stop: a session's own runs ------------------------------------------------------------------
# `cancel` is the operator's: it stops any run. `stop` may be given to an agent, because it asks whose
# the run is: only the machine and the session that started a run can stop it, and nothing overrides
# that. The machine is what the client's key says; the session is what the caller says of itself, so
# this keeps honest sessions apart and is no guard against one that lies.

# stop_mark JOB SESSION REASON NEXT [FROM PRIORITY BRANCH] — the mark of a stopped job, whole before it is
# seen. NEXT is "<job> <size> <cpus> <memory>" of the job that replaces it, or nothing.
stop_mark() {
  local f now
  f=$(cancelled_file "$1") now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  mkdir -p "$(dirname "$f")"
  {
    printf '%s %s\nhow stopped\nsession %s\n' "${PRIMARY_FACILITATOR_CLIENT:-primary}" "$now" "$2"
    [ -z "$3" ] || printf 'reason %s\n' "$3"
    [ -z "$4" ] || printf 'next %s\n' "$4"
    printf 'from %s\npriority %s\nbranch %s\n' "${5:--}" "${6:--}" "${7:--}"
    cancel_facts "$1" "$now"
  } >"${f%/*}/.${f##*/}.$$" && mv -f "${f%/*}/.${f##*/}.$$" "$f"
}
# replacement JOB — "<job> <size> <cpus> <memory>" of the last job in its chain of replacements.
replacement() {
  local next=$1 found=''
  while next=$(mark_get "${next%% *}" next) && [ -n "$next" ]; do found=$next; done
  printf '%s\n' "$found"
}
# run_replaced RUN — the run a stopped one was submitted again as, or nothing.
run_replaced() {
  local next
  next=$(mark_get "$1" next)
  if [ -n "$next" ]; then printf '%s' "${next%% *}"; return; fi
  next=$(mark_get "$1-s1" next)
  [ -z "$next" ] || run_of "${next%% *}"
}

# project_runs — the project's jobs, one per line, "|" between: job, run, machine, session,
# priority, stage, created, commit, branch, pipeline run, role it is kept to, ended (1), started (1).
project_runs() {
  local ns=primary-facilitator-$PROJECT jobs pods
  jobs=$(kc -n "$ns" get jobs -l "$LABEL/part=run" -o go-template='{{range .items}}{{.metadata.name}}|{{or (index .metadata.labels "primary-facilitator/group") .metadata.name}}|{{or (index .metadata.labels "primary-facilitator/client") ""}}|{{or (index .metadata.annotations "primary-facilitator/session") ""}}|{{.spec.template.spec.priorityClassName}}|{{index .metadata.labels "primary-facilitator/stage"}}|{{.metadata.creationTimestamp}}|{{index .metadata.annotations "primary-facilitator/ref"}}|{{or (index .metadata.annotations "primary-facilitator/branch") ""}}|{{or (index .metadata.labels "primary-facilitator/pipeline-run") ""}}|{{with .spec.template.spec.nodeSelector}}{{or (index . "primary-facilitator/role") ""}}{{end}}|{{if .metadata.deletionTimestamp}}1{{else}}{{range .status.conditions}}{{if and (eq .status "True") (or (eq .type "Complete") (eq .type "Failed"))}}1{{end}}{{end}}{{end}}
{{end}}') || return 1
  pods=$(kc -n "$ns" get pods -l "$LABEL/part=run" -o go-template='{{range .items}}{{index .metadata.labels "primary-facilitator/run"}}|{{.status.phase}}
{{end}}') || return 1
  awk -F'|' -v pods="$pods" 'BEGIN { n = split(pods, p, "\n"); for (i = 1; i <= n; i++) { split(p[i], c, "|"); if (c[2] != "" && c[2] != "Pending") on[c[1]] = 1 } }
    NF >= 12 { sub(/^primary-facilitator-/, "", $5); sub(/-[0-9]+$/, "", $5); OFS = "|"; $1 = $1; print $0 "|" (($1 in on) ? 1 : "") }' <<<"$jobs"
}

# stop_result RUN STAGE WAS NEXT WHY — one line for a program: WHY when it was refused.
stop_result() { [ -z "${PRIMARY_FACILITATOR_RESULT_FILE:-}" ] || printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" >>"$PRIMARY_FACILITATOR_RESULT_FILE"; }
stop_refuse() { stop_result "$1" '' '' '' "$2"; printf 'refused: %s: %s. Nothing was changed.\n' "$1" "$2" >&2; }

# stop_one RUN LINES — stops one run, given the project's jobs; 1 when it is refused.
stop_one() {
  local run=$1 mine me=${PRIMARY_FACILITATOR_CLIENT:-primary} session ns=primary-facilitator-$PROJECT
  local job group client owner priority stage created sha branch pipeline role ended started was=pending live='' next='' picked label cpus mem base i id made='' n
  session=$(caller_session)
  mine=$(awk -F'|' -v r="$run" '$2 == r' <<<"$2")
  if [ -z "$mine" ]; then
    if [ -n "$(cancelled_by "$run")$(cancelled_by "$run-s1")" ]; then stop_refuse "$run" "it was stopped or cancelled already"
    else stop_refuse "$run" "project $PROJECT has no such run on the cluster (a run of another project is stopped from that project; a shard is stopped with its run)"; fi
    return 1
  fi
  IFS='|' read -r job group client owner priority stage created sha branch pipeline role ended started <<<"${mine%%$'\n'*}"
  if [ -z "$owner" ]; then stop_refuse "$run" "it has no recorded session (submitted before sessions were recorded, or by a caller that named none), so nobody can be shown to have started it; the operator can: primary-facilitator cancel $run"; return 1; fi
  if [ -z "$session" ]; then stop_refuse "$run" "this call names no session (PRIMARY_FACILITATOR_RUNNER_ID, or CLAUDE_CODE_SESSION_ID); the run belongs to session $owner on $client"; return 1; fi
  if [ "$client" != "$me" ] || [ "$owner" != "$session" ]; then
    stop_refuse "$run" "it was started by session $owner on $client$([ "$priority" != land ] || printf ', as a landing run'), and this is session $session on $me; only the session that started a run may stop it"
    return 1
  fi
  if [ -n "$pipeline" ]; then stop_refuse "$run" "it is a stage of pipeline run $pipeline: primary-facilitator pipeline cancel"; return 1; fi
  while IFS='|' read -r job _ _ _ _ _ _ _ _ _ _ ended started; do
    [ -z "$ended" ] || continue
    # Marked and its job not deleted yet: another stop is a moment ahead of this one.
    [ -z "$(cancelled_by "$job")" ] || continue
    live="$live $job"
    [ -z "$started" ] || was=running
  done <<<"$mine"
  if [ -z "$live" ]; then stop_refuse "$run" "it has ended, or is being stopped already"; return 1; fi

  if [ "${REQUEUE:-0}" = 1 ]; then
    n=$(wc -l <<<"$mine" | tr -d ' ')
    [ "$(wc -w <<<"$live" | tr -d ' ')" = "$n" ] || { stop_refuse "$run" "some of its shards have ended, so it cannot be submitted again as it was: stop it without --requeue and run the stage again"; return 1; }
    # The profile the run was submitted with, kept for its follower: the caller may have moved on.
    [ ! -f "$STATE/keepers/$PROJECT/$run.conf" ] || PROFILE=$STATE/keepers/$PROJECT/$run.conf
    # And the image it was submitted with.
    PRIMARY_FACILITATOR_RUN_IMAGE=$(cat "$STATE/keepers/$PROJECT/$run.image" 2>/dev/null || true)
    i=$(pget "stage.$stage.shards")
    [ "${i:-1}" = "$n" ] || { stop_refuse "$run" "stage $stage is now cut into ${i:-1} shard(s) and this run has $n: stop it without --requeue and run the stage again"; return 1; }
    ON_PRIMARY=0
    [ "$role" != primary ] || ON_PRIMARY=1
    PRIORITY=$priority PRIMARY_FACILITATOR_BRANCH=$branch
    picked=$(pick_size "$stage") || { stop_refuse "$run" "it cannot be submitted again (the reason is above)"; return 1; }
    read -r label cpus mem <<<"$picked"
    base=$(printf '%s-%s-%s' "$stage" "$(printf '%s' "$sha" | cut -c1-7)" "$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')")
    GROUP=''
    [ "$n" = 1 ] || GROUP=$base
  fi
  if dry; then
    plan @local "stop $run (stage $stage, $was):$live"
    [ "${REQUEUE:-0}" != 1 ] || plan @local "and submit it again as a new run at size $label ($cpus CPU / $mem), priority $priority"
    stop_result "$run" "$stage" "$was" '' ''
    return 0
  fi
  if [ "${REQUEUE:-0}" = 1 ]; then
    # The replacement first: when it is not accepted the run is left as it was.
    ensure_docker_runs
    queue_rank
    for SHARD in $(seq 1 "$n"); do
      id=$base
      [ -z "$GROUP" ] || id=$base-s$SHARD
      if ! manifest "$id" "$stage" "$sha" "$label" "$cpus" "$mem" | kc apply -f - >/dev/null; then
        for id in $made $id; do kc -n "$ns" delete job "$id" --wait=false >/dev/null 2>&1 || true; done
        stop_refuse "$run" "the cluster did not accept its replacement"
        return 1
      fi
      made="$made $id"
    done
    next=$base
  fi
  for job in $live; do
    id=''
    [ -z "$next" ] || id=$(printf '%s' "$next${job#"$run"} $label $cpus $mem")
    stop_mark "$job" "$session" "$(printf '%s' "${REASON:-}" | tr -s '[:cntrl:]' ' ' | cut -c1-200)" "$id" "$client" "$priority" "${branch:--}"
  done
  going_drop "$run"
  if [ -n "$next" ]; then
    # shellcheck disable=SC2086 # job names
    going_record "$stage" "$sha" "$next" "$label" "$cpus" "$mem" $made
    keep_run "$next" $made
  fi
  for job in $live; do
    kc -n "$ns" delete job "$job" --wait=false >/dev/null 2>&1 || true
    # Its pod now, with everything in it (its Docker daemon and what that started), and not after the
    # half minute a pod is given by default: the node's room is what the caller is after.
    kc -n "$ns" delete pods -l "$LABEL/run=$job" --grace-period=5 --wait=false >/dev/null 2>&1 || true
  done
  stop_result "$run" "$stage" "$was" "$next" ''
  say "[$run] stopped ($stage, it was $was)"
  [ -z "$next" ] || say "[$next] submitted in its place: stage $stage of $(printf '%s' "$sha" | cut -c1-12), size $label ($cpus CPU / $mem), priority $priority; whoever followed $run follows it"
}

cmd_test_stop() {
  local lines run rc=0 now job group client owner priority stage created sha branch pipeline role ended started runs='' state
  need_project
  if ! dry; then
    mkdir -p "$STATE/cancelled/$PROJECT"
    find "$STATE/cancelled/$PROJECT" -type f -mtime +7 -delete 2>/dev/null || true
  fi
  # One stop at a time in a project: two at once would each submit a replacement.
  if ! dry && have flock; then exec 8>"$STATE/cancelled/.$PROJECT.lock"; flock -w 60 8 || die "another stop is still working"; fi
  lines=$(project_runs) || die "the cluster did not answer: nothing was stopped"
  if [ "${MINE:-0}" != 1 ]; then
    [ -n "$RUN" ] || die "add RUN=<id>, or MINE=1 (see make test-status)"
    stop_one "$RUN" "$lines"
    return
  fi
  [ -n "$(caller_session)" ] || { stop_refuse --mine "this call names no session (PRIMARY_FACILITATOR_RUNNER_ID, or CLAUDE_CODE_SESSION_ID)"; return 1; }
  now=$(date +%s)
  # A run is running when one of its jobs is; its age is its first job's.
  while IFS='|' read -r job group client owner priority stage created sha branch pipeline role ended started; do
    [ "$client" = "${PRIMARY_FACILITATOR_CLIENT:-primary}" ] && [ "$owner" = "$(caller_session)" ] && [ -z "$ended$pipeline" ] || continue
    case " $runs " in *" $group "*) continue ;; esac
    state=pending
    ! awk -F'|' -v r="$group" '$2 == r && $12 == "" && $13 == 1 { f = 1 } END { exit !f }' <<<"$lines" || state=running
    [ -z "${STOP_STATE:-}" ] || [ "$STOP_STATE" = "$state" ] || continue
    [ $((now - $(date -d "$created" +%s))) -ge $((${OLDER_THAN:-0} * 60)) ] || continue
    runs="$runs $group"
  done <<<"$lines"
  [ -n "$runs" ] || { say "no run of this session matches: nothing to stop"; return 0; }
  for run in $runs; do stop_one "$run" "$lines" || rc=1; done
  return "$rc"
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
  # Each run that waits: its place, what it waits behind, where and when it is expected.
  python3 "$ROOT/scripts/queue.py" --state "$STATE" --kubeconfig "$KUBECONFIG_FILE"
}

# ---- a project's stack kept for a client (docs/stacks-for-clients.md) ---------------------------
# One job per project and client, with its own Docker daemon, running the project's stack.command
# and then kept until `stack down` or until unused for stack.idle_hours. Its pod is not a run: it
# is labelled part=stack, scheduled below every test run, and never in `status` or the record.
stack_client() { printf '%s' "${PRIMARY_FACILITATOR_CLIENT:-primary}" | tr 'A-Z_.' 'a-z--' | tr -cd 'a-z0-9-' | cut -c1-40; }
stack_name() { printf 'stack-%s' "$(stack_client)"; }
stack_ns() { printf 'primary-facilitator-%s' "$PROJECT"; }
# stack_profile — the project's profile with its stack.* keys as those of a stage named stack, for
# the job manifest the runs use; the stage always has its own Docker daemon, never ends by itself
# and may live a week at most (it is removed long before when unused).
stack_profile() {
  local profile_copy
  profile_copy=$(mktemp)
  {
    grep -v '^stage\.stack\.' "$PROFILE"
    awk -F' *= *' '/^stack\./ && $1 != "stack.command" && $1 != "stack.ports" && $1 != "stack.ready" && $1 != "stack.idle_hours" {
      k = $1; sub(/^stack\./, "", k); v = $0; sub(/^[^=]*= */, "", v); print "stage.stack." k " = " v }' "$PROFILE"
    printf 'stage.stack.command = ( %s ) && echo "[stack] up" && exec sleep infinity\n' "$(pget stack.command)"
    printf 'stage.stack.inner_docker = 1\nstage.stack.timeout_minutes = 10080\n'
  } >"$profile_copy"
  printf '%s' "$profile_copy"
}
stack_touch() { kc -n "$(stack_ns)" annotate --overwrite job "$1" "$LABEL/last-used=$(date +%s)" >/dev/null 2>&1 || true; }
stack_pod() { kc -n "$(stack_ns)" get pods -l "$LABEL/run=$1" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true; }
need_stack() {
  STACK=$(stack_name)
  kc -n "$(stack_ns)" get job "$STACK" >/dev/null 2>&1 || die "no stack of $PROJECT for $(stack_client): primary-facilitator stack up"
  POD=$(stack_pod "$STACK")
  [ -n "$POD" ] || die "the stack $STACK has no pod yet: primary-facilitator stack status"
}

# stack-prune: every project's stacks unused for longer than their idle_hours are removed.
cmd_stack_prune() {
  local now line ns name last hours
  if dry; then plan @local "kubectl: delete every stack job whose last use is older than its idle_hours"; return; fi
  now=$(date +%s)
  kc get jobs -A -l "$LABEL/part=stack" -o go-template='{{range .items}}{{.metadata.namespace}} {{.metadata.name}} {{or (index .metadata.annotations "primary-facilitator/last-used") "0"}} {{or (index .metadata.annotations "primary-facilitator/idle-hours") "4"}}
{{end}}' 2>/dev/null | while read -r ns name last hours; do
    [ -n "$name" ] || continue
    if [ $((now - last)) -gt $((hours * 3600)) ]; then
      kc -n "$ns" delete job "$name" --wait=false >/dev/null 2>&1 && say "removed $ns/$name: unused for more than $hours hours"
    fi
  done
}

# stack-list: every project's stacks.
cmd_stack_list() {
  local now
  if dry; then plan @local "kubectl: the stacks of every project"; return; fi
  now=$(date +%s)
  printf '%-22s %-30s %-10s %-10s %10s\n' PROJECT STACK STATE NODE UNUSED_MIN
  kc get pods -A -l "$LABEL/part=stack" -o go-template='{{range .items}}{{index .metadata.labels "primary-facilitator/project"}} {{index .metadata.labels "primary-facilitator/run"}} {{.status.phase}} {{or .spec.nodeName "-"}} {{.metadata.namespace}}
{{end}}' 2>/dev/null | while read -r project name phase node ns; do
    [ -n "$name" ] || continue
    last=$(kc -n "$ns" get job "$name" -o go-template='{{or (index .metadata.annotations "primary-facilitator/last-used") "0"}}' 2>/dev/null || echo 0)
    printf '%-22s %-30s %-10s %-10s %10d\n' "$project" "$name" "$phase" "$node" $(((now - last) / 60))
  done
}

cmd_stack_up() {
  local dir sha ref picked label cpus mem tmp idle ready i job_yaml
  need_project
  [ -n "$(pget stack.command)" ] || die "$PROJECT declares no stack.command in its manifest (docs/stacks-for-clients.md)"
  idle=$(pget stack.idle_hours); idle=${idle:-4}
  [[ $idle =~ ^[1-9][0-9]*$ ]] || die "stack.idle_hours must be a whole number of hours, not '$idle'"
  STACK=$(stack_name)
  dir=$(expand_home "$(pget checkout)")
  ref=${REF:-HEAD}
  sha=$(git -C "$dir" rev-parse -q --verify "$ref^{commit}" 2>/dev/null) || die "REF=$ref is not a commit in $dir"
  dry || cmd_stack_prune >/dev/null 2>&1 || true
  resume_returned
  if ! dry && kc -n "$(stack_ns)" get job "$STACK" >/dev/null 2>&1; then
    stack_touch "$STACK"
    say "[$STACK] already up (one stack per client and project): primary-facilitator stack status, or stack down first"
    return 0
  fi
  tmp=$(stack_profile)
  picked=$(PROFILE=$tmp pick_size stack) || { rm -f "$tmp"; exit 1; }
  read -r label cpus mem <<<"$picked"
  # A stack starts its own Docker daemon too, and counts among a node's runs of that kind.
  ensure_docker_runs
  job_yaml=$(PROFILE=$tmp PRIORITY=new GROUP='' manifest "$STACK" stack "$sha" "$label" "$cpus" "$mem" |
    sed -e "s#$LABEL/part: run#$LABEL/part: stack#g" -e "s#priorityClassName: primary-facilitator-new#priorityClassName: primary-facilitator-stack#")
  rm -f "$tmp"
  if dry; then
    plan @local "kubectl apply   (stack $STACK of $PROJECT at $(printf '%s' "$sha" | cut -c1-12), size $label = $cpus CPU / $mem, kept until unused for $idle hours)"
    printf '%s\n' "$job_yaml" | sed 's/^/    | /'
    return
  fi
  printf '%s\n' "$job_yaml" | kc apply -f - >/dev/null
  kc -n "$(stack_ns)" annotate --overwrite job "$STACK" "$LABEL/idle-hours=$idle" "$LABEL/last-used=$(date +%s)" >/dev/null
  say "[$STACK] submitted: the stack of $PROJECT at $(printf '%s' "$sha" | cut -c1-12), size $label ($cpus CPU / $mem); below every test run in priority"
  ready=$(pget stack.ready)
  for i in $(seq 1 180); do
    POD=$(stack_pod "$STACK")
    if [ -n "$POD" ] && [ "$(kc -n "$(stack_ns)" get pod "$POD" -o jsonpath='{.status.phase}' 2>/dev/null)" = Running ]; then
      if grep -q '^\[stack\] up$' <<<"$(kc -n "$(stack_ns)" logs "$POD" -c runner 2>/dev/null)"; then
        if [ -z "$ready" ] || kc -n "$(stack_ns)" exec "$POD" -c runner -- bash -c "cd /work/checkout && $ready" >/dev/null 2>&1; then
          say "[$STACK] up on $(kc -n "$(stack_ns)" get pod "$POD" -o jsonpath='{.spec.nodeName}')${ready:+, ready}. Ports: $(pget stack.ports | tr -s ' ' || true)"
          say "  primary-facilitator stack open | exec <service> -- <command> | logs [<service>] | down"
          return 0
        fi
      fi
    elif [ -z "$(kc -n "$(stack_ns)" get job "$STACK" -o name 2>/dev/null)" ]; then
      die "the stack $STACK is gone before it was up"
    fi
    sleep 10
  done
  die "[$STACK] not up after 30 minutes: primary-facilitator stack logs"
}

cmd_stack_down() {
  need_project
  STACK=$(stack_name)
  if dry; then plan @local "kubectl delete job $STACK in $(stack_ns)"; return; fi
  kc -n "$(stack_ns)" delete job "$STACK" --wait=false >/dev/null 2>&1 || die "no stack of $PROJECT for $(stack_client)"
  say "[$STACK] removed, with everything in it"
}

cmd_stack_status() {
  local now
  need_project
  if dry; then plan @local "kubectl: the stacks of $PROJECT"; return; fi
  cmd_stack_prune || true
  now=$(date +%s)
  printf '%-34s %-10s %-10s %8s %10s\n' STACK STATE NODE MINUTES UNUSED_MIN
  kc -n "$(stack_ns)" get pods -l "$LABEL/part=stack" -o go-template='{{range .items}}{{index .metadata.labels "primary-facilitator/run"}} {{.status.phase}} {{or .spec.nodeName "-"}} {{.metadata.creationTimestamp}}
{{end}}' 2>/dev/null | while read -r name phase node created; do
    [ -n "$name" ] || continue
    last=$(kc -n "$(stack_ns)" get job "$name" -o go-template='{{or (index .metadata.annotations "primary-facilitator/last-used") "0"}}' 2>/dev/null || echo 0)
    printf '%-34s %-10s %-10s %8d %10d\n' "$name" "$phase" "$node" $(((now - $(date -d "$created" +%s)) / 60)) $(((now - last) / 60))
  done
}

cmd_stack_logs() {
  need_project
  if dry; then plan @local "kubectl logs: the stack's bring-up, or a service's own log"; return; fi
  need_stack; stack_touch "$STACK"
  if [ -n "${SERVICE:-}" ]; then
    kc -n "$(stack_ns)" exec "$POD" -c runner -- sh -c "c=\$(docker ps -q --filter label=com.docker.compose.service=$SERVICE | head -n 1); docker logs --tail 200 \"\${c:-$SERVICE}\""
  else
    kc -n "$(stack_ns)" logs "$POD" -c runner --tail 200
  fi
}

# stack-exec: SERVICE and the command as the remaining arguments, run in that service's container.
cmd_stack_exec() {
  need_project
  [ -n "${SERVICE:-}" ] || die "usage: primary-facilitator stack exec <service> -- <command …>"
  if dry; then plan @local "kubectl exec into the stack, docker exec into $SERVICE: $*"; return; fi
  need_stack; stack_touch "$STACK"
  # shellcheck disable=SC2016 # expanded in the job
  kc -n "$(stack_ns)" exec -i "$POD" -c runner -- sh -c 'c=$(docker ps -q --filter "label=com.docker.compose.service=$0" | head -n 1); exec docker exec -i "${c:-$0}" "$@"' "$SERVICE" "$@"
}

# stack-open: the stack's declared ports on this machine's localhost, until interrupted.
cmd_stack_open() {
  local args='' p
  need_project
  # STACK_OPEN_ANY_PORT=1 (a client's stack open): free ports of this machine, said by kubectl.
  for p in $(pget stack.ports); do
    if [ "${STACK_OPEN_ANY_PORT:-}" = 1 ]; then args="$args :${p##*:}"; else args="$args ${p##*:}:${p##*:}"; fi
  done
  [ -n "$args" ] || die "$PROJECT declares no stack.ports (name:port …)"
  if dry; then plan @local "kubectl port-forward the stack's ports to localhost:$args"; return; fi
  need_stack; stack_touch "$STACK"
  say "[$STACK] on localhost:$(printf '%s' "$args" | sed 's/:[0-9]*//g') — Ctrl-C to close"
  # shellcheck disable=SC2086 # several port pairs
  kc -n "$(stack_ns)" port-forward "pod/$POD" $args
}

case ${1:-} in
  stack-up) cmd_stack_up ;;
  stack-down) cmd_stack_down ;;
  stack-status) cmd_stack_status ;;
  stack-logs) cmd_stack_logs ;;
  stack-exec) shift; cmd_stack_exec "$@" ;;
  stack-open) cmd_stack_open ;;
  stack-touch) need_project; need_stack; stack_touch "$STACK" ;;
  stack-prune) cmd_stack_prune ;;
  stack-list) cmd_stack_list ;;
  run) cmd_test_run ;;
  status) cmd_test_status ;;
  logs) cmd_test_logs ;;
  cancel) cmd_test_cancel ;;
  stop) cmd_test_stop ;;
  wait) cmd_test_wait ;;
  queue) cmd_test_queue ;;
  *) die "usage: $0 run|status|logs|cancel|stop|wait|queue|stack-up|stack-down|stack-status|stack-logs|stack-exec|stack-open|stack-touch|stack-prune" ;;
esac
