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
# secret_source_ok SOURCE — whether it names a file inside the project's secrets. A manifest comes with
# a commit: one that named ../../ssh/… would have its jobs handed the primary's own keys.
secret_source_ok() { case $1 in '' | /* | *..*) return 1 ;; esac; }
# stage_secret_ids STAGE — the secret files a job of this stage gets: those without
# secret_file.<id>.stages, and those whose list names the stage (`stack` for a kept stack).
stage_secret_ids() {
  local id stages
  for id in $(secret_ids); do
    stages=$(pget "secret_file.$id.stages")
    case " $stages " in "  " | *" $1 "*) printf '%s\n' "$id" ;; esac
  done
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

# job_roles — the label selector of the nodes test jobs may run on: the test nodes, and the primary
# as well when the operator lets it take tests (primary_schedulable = 1), unless the job at hand
# may not go there (PRIMARY_FACILITATOR_TEST_NODES_ONLY=1, set by pick_size from primary_takes).
job_roles() {
  if [ "$(setting PRIMARY_SCHEDULABLE primary_schedulable 0)" = 1 ] && [ "${PRIMARY_FACILITATOR_TEST_NODES_ONLY:-0}" != 1 ]; then
    printf '%s/role in (test,primary)' "$LABEL"
  else printf '%s/role=test' "$LABEL"; fi
}

# docker_runs_on — whether runs of stages with their own Docker daemon (inner_docker = 1) are
# counted per node: docker_runs_per_node above 0, or a node with a number of its own
# (node.<name>.docker_runs). Such stages build images and start databases, and all of it is
# written to the node's one disk; three at once on one disk starved it, and on the primary the
# cluster's datastore with it (docs/findings/a-primary-disk-under-builds.md).
docker_runs_on() {
  local n
  n=$(setting DOCKER_RUNS_PER_NODE docker_runs_per_node 0)
  [[ $n =~ ^[0-9]+$ ]] || die "docker_runs_per_node must be a number (0: no limit): $n"
  [ "$n" != 0 ] || grep -Eq '^[[:space:]]*node\.[^[:space:]]+\.docker_runs[[:space:]]*=' "$CONF" 2>/dev/null
}

# docker_runs_of NODE — how many such runs the node takes at once: its own number, else
# docker_runs_per_node; 1000 stands for no limit.
docker_runs_of() {
  local n
  n=$(conf_get "node.$1.docker_runs")
  [ -n "$n" ] || n=$(setting DOCKER_RUNS_PER_NODE docker_runs_per_node 0)
  [[ $n =~ ^[0-9]+$ ]] || die "node.$1.docker_runs must be a number (0: no limit): $n"
  if [ "$n" = 0 ]; then printf '1000'; else printf '%s' "$n"; fi
}

# primary_takes STAGE — whether a job of this stage may run on the primary: the operator lets the
# primary take tests, the job is not a pipeline's (which stays on its pipeline's nodes), and it
# has no privileged Docker daemon unless primary_privileged_jobs = 1. Such a daemon can take over
# the machine it runs on, and the primary holds the cluster's credentials and every secret: code
# from a client's commit would have it.
primary_takes() {
  [ "$(setting PRIMARY_SCHEDULABLE primary_schedulable 0)" = 1 ] || return 1
  [ -z "${PRIMARY_FACILITATOR_PIPELINE:-}" ] || return 1
  [ "$(pget "stage.$1.inner_docker")" != 1 ] || [ "$(setting PRIMARY_PRIVILEGED_JOBS primary_privileged_jobs 0)" = 1 ]
}

# primary_node — the name of the node that is this primary, when it takes test jobs; nothing
# otherwise. PRIMARY_FACILITATOR_PRIMARY_NODE names it without a cluster, for tests.
primary_node() {
  [ "$(setting PRIMARY_SCHEDULABLE primary_schedulable 0)" = 1 ] || return 0
  if [ -n "${PRIMARY_FACILITATOR_PRIMARY_NODE:-}" ]; then printf '%s\n' "$PRIMARY_FACILITATOR_PRIMARY_NODE"; return; fi
  [ -f "$KUBECONFIG_FILE" ] || return 0
  kc get nodes -l "$LABEL/role=primary" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true
}

# primary_among NODES — primary_node, when it is one of NODES (lines of node_capacity); nothing
# when it is not: a primary still closed to test jobs is listed nowhere and takes nothing.
primary_among() {
  local p
  p=$(primary_node)
  [ -z "$p" ] || printf '%s\n' "$1" | awk -v p="$p" '$1 == p { print p; exit }'
}

# sized SIZES — whether every line of SIZES (stage_sizes) has CPUs and memory to count with.
sized() { printf '%s\n' "$1" | awk 'NF < 3 || $2 + 0 <= 0 || $3 + 0 <= 0 { bad = 1 } END { exit bad }'; }

# stage_nodes STAGE NODES PRIMARY — NODES (lines of node_capacity) as a run of the stage sees
# them: without the node PRIMARY when the stage may not run there (primary_takes), and without
# the nodes its node_label keeps it off (stage_labelled).
stage_nodes() {
  if [ -z "$3" ] || primary_takes "$1"; then stage_labelled "$1" "$2"
  else stage_labelled "$1" "$(printf '%s\n' "$2" | awk -v p="$3" '$1 != p')"; fi
}

# nodes_with KEY=VALUE — the names of the nodes that carry the label, on one line; fails when the
# cluster cannot say. PRIMARY_FACILITATOR_LABELLED_NODES stands in for the cluster, for tests.
nodes_with() {
  if [ -n "${PRIMARY_FACILITATOR_LABELLED_NODES+set}" ]; then printf '%s' "$PRIMARY_FACILITATOR_LABELLED_NODES"; return; fi
  [ -z "${PRIMARY_FACILITATOR_NODES_FILE:-}" ] && [ -f "$KUBECONFIG_FILE" ] || return 1
  kc --request-timeout=5s get nodes -l "$1" -o jsonpath='{range .items[*]}{.metadata.name} {end}' 2>/dev/null
}

# stage_labelled STAGE NODES — NODES without those that lack the stage's node_label: its jobs are
# never placed there, so their room is not the stage's. Counted, a run took a size only such a
# node had room for, and waited while a smaller one could have started. All of NODES without a
# node_label, or when the cluster does not say which nodes carry it.
stage_labelled() {
  local label names
  label=$(pget "stage.$1.node_label")
  if [ -n "$label" ] && names=$(nodes_with "$label"); then
    printf '%s\n' "$2" | awk -v w=" $names " 'NF && index(w, " " $1 " ")'
  else printf '%s\n' "$2"; fi
}

# stage_never_on STAGE NODES PRIMARY — one line per node of NODES that no run of the stage can
# ever go to, and why: "<node> primary" (the primary is closed to this stage), "<node> label"
# (it lacks the stage's node_label) or "<node> size" (the stage's smallest size is more than the node offers when nothing runs on it). Capacity
# that stands idle while runs of the stage wait is one of these.
stage_never_on() {
  local sizes closed=$3 label cpus mem open
  ! primary_takes "$1" || closed=''
  open=$(stage_labelled "$1" "$2" | awk '{ printf "%s ", $1 }')
  # "millicpu:Mi" per size, on one line: not every awk takes a newline in a -v value.
  sizes=$(stage_sizes "$1" | while read -r label cpus mem; do printf '%s:%s ' "$(to_millicpu "$cpus")" "$(to_mi "$mem")"; done)
  printf '%s\n' "$2" | awk -v closed="$closed" -v open=" $open" -v sizes="$sizes" '
    BEGIN { n = split(sizes, s, " ") }
    NF == 0 { next }
    $1 == closed { print $1, "primary"; next }
    !index(open, " " $1 " ") { print $1, "label"; next }
    { ok = 0; for (i = 1; i <= n; i++) { split(s[i], f, ":"); if ($2 >= f[1] + 0 && $3 >= f[2] + 0) ok = 1 } if (!ok) print $1, "size" }'
}

# node_capacity — one line per node that takes test jobs: name allocatable_millicpu allocatable_Mi
# free_millicpu free_Mi (free = allocatable minus what running pods have requested), and when the
# node carries the operator's limit on runs with their own Docker daemon (docker_runs_per_node)
# two more: allocatable and free docker-runs. The test nodes,
# and the primary too when primary_schedulable = 1: its allocatable is then what is left after
# the reserve kept for the cluster itself. PRIMARY_FACILITATOR_NODES_FILE replaces the cluster
# with a file of such lines, for tests.
# A node out of scheduling or not Ready has nothing free; with --reserved, what its pods leave.
# shellcheck disable=SC2120  # the argument is passed by scripts/cluster.sh
node_capacity() {
  if [ -n "${PRIMARY_FACILITATOR_NODES_FILE:-}" ]; then cat "$PRIMARY_FACILITATOR_NODES_FILE"; return; fi
  [ -f "$KUBECONFIG_FILE" ] || return 0
  # Read as JSON by scripts/queue.py: the text of `kubectl describe` was parsed here before,
  # and its layout and units are not an interface.
  python3 "$ROOT/scripts/queue.py" --kubeconfig "$KUBECONFIG_FILE" \
    --capacity "$(case $(job_roles) in *primary*) echo test,primary ;; *) echo test ;; esac)" "$@" 2>/dev/null || true
}

# nodes_for_run — node_capacity as a run sees it. A run of a pipeline (PRIMARY_FACILITATOR_PIPELINE)
# sees only that pipeline's nodes: its test jobs are kept to them. Any other run sees the nodes
# of a pipeline that is in use as having nothing free: they are closed to it until the pipeline
# is given back.
# runs_waiting — how many test runs of any project wait for a node to have room now: pods of a
# run the scheduler left unplaced for want of CPU, memory or docker-run slots (PodScheduled False,
# "Insufficient …"). A pod placed and still pulling its image, or one no node's labels allow,
# does not count: they do not wait for room, and counted they kept every later run at its
# smallest size under size_policy throughput. PRIMARY_FACILITATOR_WAITING replaces the cluster
# with a number, and PRIMARY_FACILITATOR_PENDING_PODS with lines "<status>|<message>", for tests.
runs_waiting() {
  if [ -n "${PRIMARY_FACILITATOR_WAITING:-}" ]; then printf '%s\n' "$PRIMARY_FACILITATOR_WAITING"; return; fi
  { if [ -n "${PRIMARY_FACILITATOR_PENDING_PODS:-}" ]; then printf '%s\n' "$PRIMARY_FACILITATOR_PENDING_PODS"
    elif [ -f "$KUBECONFIG_FILE" ]; then
      kc --request-timeout=5s get pods -A -l "$LABEL/part=run" --field-selector=status.phase=Pending \
        -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="PodScheduled")].status}|{.status.conditions[?(@.type=="PodScheduled")].message}{"\n"}{end}' 2>/dev/null || true
    fi; } | awk -F'|' '$1 == "False" && $2 ~ /Insufficient/ { n++ } END { print n + 0 }'
}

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

# benchmark_summary — the project's record of measurements as text for a person or an agent:
# per stage and node what runs reserved against what they used, and the machines as measured.
benchmark_summary() {
  local runs=$STATE/benchmarks/$PROJECT/runs.tsv f st inner_stages=' '
  printf 'Measurements of project %s on this cluster. Written %s from %s\n' "$PROJECT" "$(date -u +%Y-%m-%dT%H:%MZ)" "$runs"
  printf 'One line per stage, size and node. USED_CPUS is CPU time over wall time: about 1 means the stage did one thing at a time.\n'
  printf 'PEAK_MB is the most memory the stage held, its own containers included where the run measured them.\n\n'
  if [ -s "$runs" ]; then
    # Stages that start containers, by the profile or by any run of theirs the record marks so
    # (a stage a client's manifest brings is not in the profile here): a run recorded before
    # the record said so is then read the same way.
    for st in $(tail -n +2 "$runs" | cut -f3 | sort -u); do
      [ "$(pget "stage.$st.inner_docker" 2>/dev/null || true)" != 1 ] || inner_stages="$inner_stages$st "
    done
    for st in $(tail -n +2 "$runs" | awk -F'\t' '$14 ~ /^inner/ { print $3 }' | sort -u); do
      case $inner_stages in *" $st "*) ;; *) inner_stages="$inner_stages$st " ;; esac
    done
    printf '%-18s %-8s %-12s %5s %6s %8s %8s %8s %9s %9s %9s %8s\n' STAGE SIZE NODE RUNS PASSED MEDIAN_S MIN_S MAX_S RESERVED USED_CPUS RESERV_MB PEAK_MB
    awk -F'\t' 'NR > 1 { print $3 "\t" $4 "\t" $5 "\t" $9 "\t" $0 }' "$runs" | sort -t "$(printf '\t')" -k1,1 -k2,2 -k3,3 -k4,4n | awk -F'\t' -v inner_stages="$inner_stages" '
      function flush(   med) {
        if (!n) return
        med = (n % 2) ? s[(n + 1) / 2] : int((s[n / 2] + s[n / 2 + 1]) / 2)
        printf "%-18s %-8s %-12s %5d %6d %8d %8d %8d %9.1f %9s %9d %8s\n", st, sz, nd, n, ok, med, s[1], s[n], rc / 1000, (cw ? sprintf("%.1f", cs / cw) : "-"), rm, (pk ? pk : "-")
        # A size that asks for far more than its runs used keeps other runs off the node.
        # For a stage that starts containers, a run recorded without the figures of its containers
        # measured the runner alone: the suite ran in the daemon beside it. Such runs are left
        # out of what was used; with none measured, nothing is suggested.
        if (inner && !meas) {
          notes = notes sprintf("  %s %s on %s starts containers: USED_CPUS and PEAK_MB are its runner alone, not the suite; size it from the suite'"'"'s own figures\n", st, sz, nd)
          n = ok = cs = cw = pk = oom = inner = meas = 0
          return
        }
        if (inner)
          notes = notes sprintf("  %s %s on %s: USED_CPUS and PEAK_MB are from its %d run(s) with the containers measured; %d earlier run(s) measured the runner alone and are left out\n", st, sz, nd, meas, inner)
        if (pk && rm > 2 * pk && !oom) {
          want = int((pk * 1.5 + 255) / 256) * 256; if (want < 512) want = 512
          hints = hints sprintf("  %s %s on %s reserves %d MB and peaked at %d MB: %d MB would hold it\n", st, sz, nd, rm, pk, want)
        }
        if (cw && cs / cw < rc / 2000)
          hints = hints sprintf("  %s %s on %s reserves %.1f CPUs and used %.1f: its command does not use what the size gives it\n", st, sz, nd, rc / 1000, cs / cw)
        n = ok = cs = cw = pk = oom = inner = meas = 0
      }
      # A run stopped on purpose says nothing about the stage: it is left out here, and listed below.
      $14 == "cancelled" || $14 == "stopped" { next }
      { k = $1 FS $2 FS $3; if (k != last) { flush(); last = k; st = $1; sz = $2; nd = $3 }
        s[++n] = $4; rc = $10; rm = $11; if ($14 == "passed") ok++
        # No less memory is suggested for a size that has run out of it.
        if ($14 == "out-of-memory") oom = 1
        if ($18 == "inner" || ($18 != "inner-measured" && index(inner_stages, " " $1 " "))) { inner++; next }
        meas++
        if ($15 != "-" && $13 > 0) { cs += $15; cw += $13 }
        if ($16 != "-" && $16 + 0 > pk) pk = $16 + 0 }
      END { flush(); if (notes) printf "\nRead with care:\n%s", notes; if (hints) printf "\nSizes worth a look (the manifest is the project'"'"'s to change):\n%s", hints }'
    printf '\nLast runs%s:\n' "${BENCHMARK_STAGE:+ of stage $BENCHMARK_STAGE}${BENCHMARK_NODE:+ on node $BENCHMARK_NODE}"
    { head -n 1 "$runs"; tail -n +2 "$runs" | awk -F'\t' -v s="${BENCHMARK_STAGE:-}" -v n="${BENCHMARK_NODE:-}" '(s == "" || $3 == s) && (n == "" || $5 == n)' | tail -n "${BENCHMARK_LAST:-15}"; } | awk -F'\t' '{ printf "%-21s %-30s %-14s %-7s %-10s %6s %7s %-14s %8s %8s  %s\n", $1, $2, $3, $4, $5, $8, $9, $10, $11, $12, $13 }'
  else
    printf 'No run of this project has been recorded yet.\n'
  fi
  printf '\nThe machines, as make node-benchmark measured them (higher is faster):\n'
  printf '%-12s %5s %7s %9s %9s %10s  %s\n' NODE CPUS MEM_GB ONE_CORE ALL_CORES SYNC_IOPS MEASURED
  for f in "$STATE"/nodes/*.benchmark; do
    [ -f "$f" ] || continue
    printf '%-12s %5s %7s %9s %9s %10s  %s%s\n' "$(basename "$f" .benchmark)" "$(sed -n 's/^cpus=//p' "$f")" "$(sed -n 's/^mem_gb=//p' "$f")" \
      "$(sed -n 's/^cpu_single=//p' "$f")" "$(sed -n 's/^cpu_all=//p' "$f")" "$(sed -n 's/^disk_sync_write_iops=//p' "$f")" \
      "$(sed -n 's/^measured=//p' "$f")" "$([ "$(sed -n 's/^busy=//p' "$f")" = 1 ] && printf ' (machine was busy)' || true)"
  done
}

# record_run RUN CODE — one line per finished run in config/local/state/benchmarks/<project>/runs.tsv:
# what it reserved, where it ran, how long it waited and ran, and what it really used (the
# "used:" line the job prints at its end). Text, kept for as long as the operator keeps it; the
# summary beside it is written again from it every time. A run is followed by whoever waits for
# it, from the primary and from clients at once: the first to get here records it, once.
record_run() {
  local id=$1 rc=$2 dir=$STATE/benchmarks/$PROJECT log=$STATE/runs/$PROJECT/$1.log node stage size cpu mem created started finished used iused cs peak secs queued result tries=0 part held='' header total_cpu=0 total_mem=0 parts=0 inner
  # A cancelled run whose pod was gone before its follower could read it: what cancel read of it.
  if [ -z "${FACTS:-}" ] && { [ "$rc:${ENDED:-}" = 130:cancelled ] || [ "$rc:${ENDED:-}" = 97:stopped ]; }; then
    FACTS=$(sed -n 's/^facts //p' "$STATE/cancelled/$PROJECT/$id" 2>/dev/null | head -n 1)
  fi
  [ -n "${FACTS:-}" ] || return 0
  IFS='|' read -r node stage size cpu mem created started finished <<<"$FACTS"
  [ -n "$started" ] && [ -n "$finished" ] || return 0
  # What a run reserved is its whole pod: the runner and, for a stage that starts containers,
  # its Docker daemon; the cluster gives one figure per container, joined by "+". (Only the
  # runner was counted, so such a stage looked as if it reserved a fifth of its size.) What it
  # used is still the runner's alone, and the last column says when that is not the whole story.
  for part in ${cpu//+/ }; do total_cpu=$((total_cpu + $(to_millicpu "$part"))); parts=$((parts + 1)); done
  for part in ${mem//+/ }; do total_mem=$((total_mem + $(to_mi "$part"))); done
  if [ "$parts" -gt 1 ]; then inner=inner; else inner=-; fi
  secs=$(($(date -d "$finished" +%s) - $(date -d "$started" +%s)))
  queued=$(($(date -d "$started" +%s) - $(date -d "$created" +%s)))
  used=$(grep -a '^\[run-stage\] used: ' "$log" 2>/dev/null | tail -n 1 || true)
  cs=$(printf '%s' "$used" | sed -n 's/.*cpu_seconds=\([0-9]*\).*/\1/p')
  peak=$(printf '%s' "$used" | sed -n 's/.*memory_peak_mb=\([0-9]*\).*/\1/p')
  held=$(printf '%s' "$used" | sed -n 's/.*throttled_seconds=\([0-9]*\).*/\1/p')
  # A stage that starts containers also prints what they used (sampled from its Docker daemon):
  # added to the runner's, the figures are the whole pod's, and the record says so.
  iused=$(grep -a '^\[run-stage\] inner used: ' "$log" 2>/dev/null | tail -n 1 || true)
  if [ -n "$iused" ] && [ -n "$cs$peak" ]; then
    cs=$(( ${cs:-0} + $(printf '%s' "$iused" | sed -n 's/.*cpu_seconds=\([0-9]*\).*/\1/p') ))
    peak=$(( ${peak:-0} + $(printf '%s' "$iused" | sed -n 's/.*memory_peak_mb=\([0-9]*\).*/\1/p') ))
    part=$(printf '%s' "$iused" | sed -n 's/.*throttled_seconds=\([0-9]*\).*/\1/p')
    [ -z "$part" ] || held=$(( ${held:-0} + part ))
    inner='inner-measured'
  fi
  case "$rc:${ENDED:-}" in 0:*) result=passed ;; *:out-of-memory) result=out-of-memory ;; 130:cancelled) result=cancelled ;; 97:stopped) result=stopped ;; 93:*) result=no-verdict ;; *) result="exit-$rc" ;; esac
  mkdir -p "$dir"
  # One at a time, so two followers cannot both find the run absent. flock, whose lock goes
  # with the process: one that is killed leaves nothing behind. A directory as the lock was not
  # enough: the mkdir of uutils, the default on Ubuntu 26.04, told two callers at once that each
  # had made it (met: runs in the record twice, at the same second). Without flock, the
  # directory still, passed after five seconds when a killed follower left it.
  if have flock; then
    exec 7>"$dir/.record-lock"
    flock -w 30 7 || true
  else
    until mkdir "$dir/.recording" 2>/dev/null; do
      tries=$((tries + 1))
      [ "$tries" -lt 50 ] || break
      sleep 0.1
    done
  fi
  header=$(printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\tcontainers\tthrottled_s')
  [ -s "$dir/runs.tsv" ] || printf '%s\n' "$header" >"$dir/runs.tsv"
  # A record begun before a column was added gets today's header; its older lines lack the later
  # columns, which reads as not measured. Every reader takes the columns by position, so the
  # header only has to name them right (met: a record begun before `containers` whose header named
  # 13 columns over lines of 14).
  if [ "$(head -n 1 "$dir/runs.tsv")" != "$header" ]; then
    awk -v h="$header" 'NR == 1 { print h; next } { print }' "$dir/runs.tsv" >"$dir/runs.tsv.$$" && mv -f "$dir/runs.tsv.$$" "$dir/runs.tsv"
  fi
  if ! cut -f2 "$dir/runs.tsv" | grep -qxF -- "$id"; then
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$finished" "$id" "$stage" "${size:--}" "$node" \
      "$total_cpu" "$total_mem" "$queued" "$secs" "$result" "${cs:--}" "${peak:--}" "${PRIMARY_FACILITATOR_CLIENT:-primary}" "$inner" "${held:--}" >>"$dir/runs.tsv"
    benchmark_summary >"$dir/summary.txt.$$" && mv -f "$dir/summary.txt.$$" "$dir/summary.txt"
  fi
  # The directory is also what an earlier version left when it was killed.
  rmdir "$dir/.recording" 2>/dev/null || true
  if have flock; then exec 7>&-; fi
}

# fits COLUMN_CPU COLUMN_MEM CPUS MEMORY — how many nodes (stdin: node_capacity) have that much.
# fits COL_CPU COL_MEM CPUS MEMORY — how many of the node lines have room for one run of that size,
# in those columns (4 5: free now; 2 3: ever). With FITS_SLOTS=1, for a stage with its own Docker
# daemon, a node that carries docker-runs needs one of them free (now) or at all (ever).
fits() {
  awk -v cc="$1" -v cm="$2" -v c="$(to_millicpu "$3")" -v m="$(to_mi "$4")" -v sl="${FITS_SLOTS:-0}" \
    '$cc >= c && $cm >= m && (sl != 1 || NF < 7 || (cc == 4 ? $7 : $6) >= 1) { n++ } END { print n + 0 }'
}

